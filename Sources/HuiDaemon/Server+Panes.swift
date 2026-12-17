import Foundation
import HuiServer

/// 中継接続(attach / input / resize)と、PTY master の読み書き・子の終了の検知
extension Server {
    /// 子が終わっていないかをこの間隔で確かめる。孫が slave を開いたままだと master が EOF にならないため
    static let reapInterval: Duration = .milliseconds(250)
    /// master の EOF と子の回収できる時点はほぼ同時なので、EOF の直後だけ短い間隔で見る。
    /// 端末を閉じて動き続ける子もいるので、短い間隔で見続けはしない
    static let reapRetryInterval: Duration = .milliseconds(10)
    static let reapRetryWindow: Duration = .milliseconds(200)
    /// 子を回収した後、master の EOF をこれだけ待つ。過ぎたら残りを読んでから終わらせる
    static let exitDrainGrace: Duration = .milliseconds(500)
    /// 中継への送り待ちがこれを超えたら master を読むのを止め、子の出力側を待たせる
    static let outputHighWater = 1024 * 1024
    /// 1 回の poll で master から読む上限。出し続ける子が他の接続を飢えさせないように
    static let maxReadsPerWakeup = 16

    // MARK: - Attach

    func handleAttach(_ frame: Frame, from connection: Connection) {
        guard let request = try? frame.decode(AttachRequest.self) else { return drop(connection) }
        // vt は 0 桁・0 行の端末を作れず、その大きさへの resize もできない
        guard request.cols > 0, request.rows > 0 else {
            log("dropping attach for pane \(request.pane): invalid size \(request.cols)x\(request.rows)")
            return drop(connection)
        }
        if let pane = panes[request.pane] {
            reattach(pane, request: request, connection: connection)
            return
        }
        guard !shuttingDown else { return drop(connection) }
        var env = request.env
        env[PaneEnvironment.paneKey] = request.pane.uuidString
        let command = ShellCommand.make(
            command: request.command, integration: request.shellIntegration, env: env,
            loginShell: ShellCommand.defaultLoginShell(environment: env), home: home,
            fileExists: { FileManager.default.fileExists(atPath: $0) })
        let host: PaneHost
        let terminal: VTTerminal
        do {
            // 端末を先に作る。シェルを起こした後で作れないと、起きたシェルを片付けることになる
            terminal = try VTTerminal(cols: request.cols, rows: request.rows, scrollbackLines: scrollbackLines)
            host = try launcher.start(
                id: request.pane, cwd: request.cwd, command: command, cols: request.cols, rows: request.rows,
                home: home)
        } catch {
            log("could not start \(command.path) for pane \(request.pane): \(error)")
            // ペインは作れていないので paneExited は流さない。中継には端末に残る形で理由を見せて終わらせる
            send(
                Frame(.output, payload: Data("[hui: could not start \(command.path): \(error)]\r\n".utf8)),
                to: connection)
            send(try? Frame(.exited, json: ExitedMessage(status: .exited(127), runtimeMilliseconds: 0)), to: connection)
            closeAfterFlush(connection)
            return
        }
        let pane = ServerPane(host: host, terminal: terminal, helperName: helperName)
        panes[pane.id] = pane
        if pane.refreshProcess() { paneProcessDidChange(pane) }
        idleDeadline = nil
        connection.kind = .pane(pane.id)
        pane.connection = connection
        send(try? Frame(.attached, json: AttachedReply(pid: host.pid)), to: connection)
    }

    private func reattach(_ pane: ServerPane, request: AttachRequest, connection: Connection) {
        if let old = pane.connection { drop(old) }
        connection.kind = .pane(pane.id)
        pane.connection = connection
        send(try? Frame(.attached, json: AttachedReply(pid: pane.host.pid)), to: connection)
        guard connections[connection.fd] != nil else { return }
        sendReplay(pane.replay(cols: request.cols, rows: request.rows), to: connection)
        guard connections[connection.fd] != nil else { return }
        let current = pane.host.size
        if current.cols != request.cols || current.rows != request.rows {
            pane.resize(cols: request.cols, rows: request.rows)
        }
    }

    func handlePaneFrame(_ frame: Frame, for id: UUID) {
        guard let pane = panes[id] else { return }
        switch frame.kind {
        case .input:
            if !pane.queueInput(frame.payload) {
                log("pane \(id): input backlog over \(ServerPane.maxPendingInput) bytes, dropping input")
            }
        case .resize:
            guard let request = try? frame.decode(ResizeRequest.self) else { return }
            pane.resize(cols: request.cols, rows: request.rows)
        default:
            // 未知の type は読み飛ばす(メッセージの追加で protocol を上げないため)
            break
        }
    }

    // MARK: - Master

    /// EOF 後の master は POLLHUP を出し続けるので poll に入れない。送り詰まりの間も、入力待ちが無ければ入れない
    func pollEvents(for pane: ServerPane) -> Int16 {
        guard !pane.reachedEOF else { return 0 }
        var events: Int16 = 0
        if (pane.connection?.outgoing.count ?? 0) < Self.outputHighWater { events |= Int16(POLLIN) }
        if !pane.pendingInput.isEmpty { events |= Int16(POLLOUT) }
        return events
    }

    func serviceMaster(of id: UUID, revents: Int16, buffer: inout [UInt8]) {
        guard let pane = panes[id] else { return }
        if revents & Int16(POLLOUT) != 0 { pane.flushInput() }
        if revents & Int16(POLLIN | POLLHUP | POLLERR | POLLNVAL) != 0 {
            readMaster(pane, buffer: &buffer)
        }
    }

    private func readMaster(_ pane: ServerPane, buffer: inout [UInt8]) {
        // macOS の PTY は 1 回の read で 1KB ほどしか返さないので、この起床で読めたぶんを 1 つの frame にまとめて送る
        var output = FrameBuilder(.output)
        var reachedEOF = false
        for _ in 0..<Self.maxReadsPerWakeup {
            let n = pane.host.read(into: &buffer)
            guard n > 0 else {
                reachedEOF = n == 0
                break
            }
            // 7501 の応答は、この出力を中継へ流す前に入力へ入れる。Claude Code は問い合わせのあとに flush として DA1 を送り、
            // 端末(中継の先)が答えた時点で 7501 の応答が来ていなければ「非対応」と決める。流してから入れると、その答えに追い越されうる
            let record = buffer.withUnsafeBytes { raw in
                let bytes = UnsafeRawBufferPointer(rebasing: raw[0..<n])
                if pane.connection != nil { output.append(bytes) }
                return pane.record(bytes)
            }
            if record.statusChanged { paneStatusDidChange(pane) }
            if let finished = record.finished { commandDidFinish(pane, finished) }
        }
        if output.payloadCount > 0, let connection = pane.connection {
            sendEncoded(output.encoded, to: connection)
        }
        // exited は残りの出力の後に送る
        if reachedEOF {
            let now = clock.now
            pane.markEOF(now: now)
            if pane.reap(now: now) != nil { finish(pane) }
        }
    }

    // MARK: - Timers

    func paneDeadlines() -> [ContinuousClock.Instant] {
        var deadlines: [ContinuousClock.Instant] = []
        for pane in panes.values {
            if let reapedAt = pane.reapedAt, !pane.reachedEOF {
                deadlines.append(reapedAt.advanced(by: Self.exitDrainGrace))
            }
        }
        if !panes.isEmpty, let nextReapCheck { deadlines.append(nextReapCheck) }
        return deadlines
    }

    func servicePanes(now: ContinuousClock.Instant) {
        guard !panes.isEmpty else {
            nextReapCheck = nil
            return
        }
        if nextReapCheck.map({ $0 <= now }) ?? true {
            for pane in panes.values where pane.isAlive {
                pane.reap(now: now)
                if pane.isAlive, pane.refreshProcess() { paneProcessDidChange(pane) }
            }
            nextReapCheck = now.advanced(by: Self.reapInterval)
        }
        var buffer: [UInt8]?
        for pane in Array(panes.values) where !pane.isAlive {
            if pane.reachedEOF {
                finish(pane)
            } else if let reapedAt = pane.reapedAt, now >= reapedAt.advanced(by: Self.exitDrainGrace) {
                // 孫が slave を開いたままで EOF が来ない。溜まっている出力だけは送ってから終わらせる
                if buffer == nil { buffer = [UInt8](repeating: 0, count: 64 * 1024) }
                readMaster(pane, buffer: &buffer!)
                if panes[pane.id] != nil { finish(pane) }
            }
        }
        let justHitEOF = panes.values.contains { pane in
            pane.isAlive && pane.eofAt.map { now < $0.advanced(by: Self.reapRetryWindow) } ?? false
        }
        if justHitEOF, let check = nextReapCheck {
            nextReapCheck = min(check, now.advanced(by: Self.reapRetryInterval))
        }
    }

    private func finish(_ pane: ServerPane) {
        guard let status = pane.exitStatus, panes[pane.id] === pane else { return }
        let runtime = pane.host.runtimeMilliseconds
        if let connection = pane.connection {
            pane.connection = nil
            send(try? Frame(.exited, json: ExitedMessage(status: status, runtimeMilliseconds: runtime)), to: connection)
            if connections[connection.fd] != nil { closeAfterFlush(connection) }
        }
        pane.host.close()
        paneDidExit(PaneExitedEvent(pane: pane.id, status: status, runtimeMilliseconds: runtime))
    }
}
