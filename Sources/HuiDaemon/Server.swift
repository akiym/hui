import Foundation
import HuiServer

#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

public enum ServerError: Error {
    case alreadyRunning
    case bind(Int32)
    case lock(Int32)
}

// シグナルハンドラはキャプチャできないので、起こす先の fd をグローバルに置く
nonisolated(unsafe) private var signalWakeFD: Int32 = -1
nonisolated(unsafe) private var terminateRequested: sig_atomic_t = 0

private func handleTerminate(_: Int32) {
    let saved = errno
    terminateRequested = 1
    var byte: UInt8 = 1
    _ = write(signalWakeFD, &byte, 1)
    errno = saved
}

/// 状態は `run` のループを回すスレッドだけが触る。別スレッドから呼べるのは `paneCount` と `terminate()` で、
/// それぞれ専用の lock を通す
public final class Server: @unchecked Sendable {
    public static let startupGrace: Duration = .seconds(10)
    public static let idleGrace: Duration = .seconds(2)
    static let killEscalation: Duration = .seconds(1)
    /// 読まない相手のためにメモリを食い続けないよう、送り待ちがこれを超えた接続は切る
    static let maxOutgoing = 4 * 1024 * 1024
    /// shutdown で SIGKILL を送った後、それでも残るペインをこれ以上は待たない
    static let shutdownStragglerGrace: Duration = .seconds(2)

    private let paths: ServerPaths
    private let version: String
    let scrollbackLines: Int
    private let idleGraceDuration: Duration
    let clock = ContinuousClock()
    let home: String
    /// 前景の名前がこれなら、子がまだシェルを exec していない
    let helperName: String
    let launcher: PaneLauncher

    /// socket は 0600 で作るが、権限が後から緩んだときのために繋いできた相手の uid も確かめる
    private let allowedUID: uid_t

    private var lockFD: Int32 = -1
    private var listenFD: Int32 = -1
    private var wakeRead: Int32 = -1
    private var wakeWrite: Int32 = -1
    private var released = false

    var connections: [Int32: Connection] = [:]
    var panes: [UUID: ServerPane] = [:] {
        didSet { countLock.withLock { publishedPaneCount = panes.count } }
    }
    var spawns = SpawnBook()
    private var killDeadlines: [UUID: ContinuousClock.Instant] = [:]
    var idleDeadline: ContinuousClock.Instant?
    private(set) var shuttingDown = false
    private var shutdownDeadline: ContinuousClock.Instant?
    var nextReapCheck: ContinuousClock.Instant?

    private let countLock = NSLock()
    private var publishedPaneCount = 0
    private let terminateLock = NSLock()
    private var terminateCalled = false

    public var paneCount: Int { countLock.withLock { publishedPaneCount } }

    public init(
        paths: ServerPaths, version: String, scrollbackLines: Int = ServerPane.defaultScrollbackLines,
        idleGrace: Duration = Server.idleGrace, startupGrace: Duration = Server.startupGrace, helper: URL,
        allowedUID: uid_t = getuid(), paneIsolation: PaneIsolation = .none, paneStub: URL? = nil,
        panePIDTimeout: Duration = .seconds(1)
    ) throws {
        self.paths = paths
        launcher = PaneLauncher(
            isolation: paneIsolation, paths: paths, helper: helper, stub: paneStub ?? helper, pidTimeout: panePIDTimeout
        )
        self.allowedUID = allowedUID
        helperName = helper.lastPathComponent
        self.version = version
        self.scrollbackLines = scrollbackLines
        self.idleGraceDuration = idleGrace
        self.home = Self.ownHome()

        try paths.ensureDirectory()
        lockFD = open(paths.lock.path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard lockFD >= 0 else { throw ServerError.lock(errno) }
        if flock(lockFD, LOCK_EX | LOCK_NB) != 0 {
            let error = errno
            UnixSocket.closeFD(lockFD)
            lockFD = -1
            throw error == EWOULDBLOCK ? ServerError.alreadyRunning : ServerError.lock(error)
        }
        launcher.removeLeftovers()

        do {
            try listen()
            try makeWakePipe()
        } catch {
            release()
            throw error
        }
        idleDeadline = clock.now.advanced(by: startupGrace)
    }

    deinit { release() }

    private static func ownHome() -> String {
        if let home = ProcessInfo.processInfo.environment["HOME"], !home.isEmpty { return home }
        if let pw = getpwuid(getuid()), let dir = pw.pointee.pw_dir { return String(cString: dir) }
        return "/"
    }

    private func listen() throws {
        let path = paths.socket.path
        guard let addr = UnixSocket.address(path) else { throw ServerError.bind(ENAMETOOLONG) }
        // lock を持っている以上、残っている socket は前の huid が消し損ねたもの
        unlink(path)
        listenFD = UnixSocket.makeStream()
        guard listenFD >= 0 else { throw ServerError.bind(errno) }
        // bind してから chmod するまでの間に他人が繋げないよう、作られる時点で 0600 にする
        let oldMask = umask(0o077)
        let bound = UnixSocket.bind(listenFD, addr)
        let bindError = errno
        umask(oldMask)
        guard bound == 0 else { throw ServerError.bind(bindError) }
        _ = chmod(path, 0o600)
        // ペインの起動はループを止めて待つので、hui が全ペインを一斉に開き直すとそのあいだの接続が溜まる
        guard sysListen(listenFD, 128) == 0 else { throw ServerError.bind(errno) }
        UnixSocket.setNonBlocking(listenFD)
    }

    private func makeWakePipe() throws {
        var fds: [Int32] = [-1, -1]
        guard pipe(&fds) == 0 else { throw ServerError.bind(errno) }
        wakeRead = fds[0]
        wakeWrite = fds[1]
        for fd in fds {
            UnixSocket.setCloseOnExec(fd)
            UnixSocket.setNonBlocking(fd)
        }
    }

    /// socket を消してから lock を放す。逆だと、次に lock を取った huid の socket を消してしまう
    private func release() {
        guard !released else { return }
        released = true
        for fd in connections.keys { UnixSocket.closeFD(fd) }
        connections.removeAll()
        if listenFD >= 0 {
            UnixSocket.closeFD(listenFD)
            unlink(paths.socket.path)
            listenFD = -1
        }
        if wakeRead >= 0 { UnixSocket.closeFD(wakeRead) }
        if wakeWrite >= 0 { UnixSocket.closeFD(wakeWrite) }
        wakeRead = -1
        wakeWrite = -1
        if lockFD >= 0 {
            _ = flock(lockFD, LOCK_UN)
            UnixSocket.closeFD(lockFD)
            lockFD = -1
        }
    }

    // MARK: - Loop

    public func run() {
        guard !released else { return }
        installSignalHandlers()
        log("huid \(version) listening on \(paths.socket.path) (pid \(getpid()))")
        let reason = loop()
        log("huid exiting: \(reason)")
        // SIGTERM では SIGHUP を送ってすぐ抜けるので、finish を通らなかったペインのジョブとディレクトリをここで片付ける
        for pane in panes.values { pane.host.close() }
        launcher.removeEmptyPaneRoot()
        flushBestEffort()
        // テストのように run が返ってもプロセスが続く場合、SIGTERM で死ねなくなるのを避ける
        if signalWakeFD == wakeWrite {
            signal(SIGTERM, SIG_DFL)
            signalWakeFD = -1
        }
        release()
    }

    /// SIGTERM を受けたときと同じ終わり方をさせる。シグナルはプロセス全体に届くので、同じプロセスで Server を回すテストはこちらを使う
    func terminate() {
        terminateLock.withLock { terminateCalled = true }
        var byte: UInt8 = 1
        _ = write(wakeWrite, &byte, 1)
    }

    private func installSignalHandlers() {
        signal(SIGHUP, SIG_IGN)
        signal(SIGPIPE, SIG_IGN)
        terminateRequested = 0
        signalWakeFD = wakeWrite
        signal(SIGTERM, handleTerminate)
        // 起動元がシグナルをブロックしたスレッドから spawn していても SIGTERM で終われるように
        var terminate = sigset_t()
        sigemptyset(&terminate)
        sigaddset(&terminate, SIGTERM)
        pthread_sigmask(SIG_UNBLOCK, &terminate, nil)
    }

    private func loop() -> String {
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            if terminateRequested != 0 || terminateLock.withLock({ terminateCalled }) {
                for pane in panes.values { pane.sendHangup() }
                return "SIGTERM"
            }
            let now = clock.now
            fireKillDeadlines(now: now)
            servicePanes(now: now)
            if shuttingDown && panes.isEmpty { return "shutdown requested" }
            if shuttingDown, let deadline = shutdownDeadline, now >= deadline {
                return "shutdown requested (\(panes.count) panes did not exit)"
            }
            if let deadline = idleDeadline, now >= deadline {
                idleDeadline = nil
                if isIdle { return "idle" }
            }

            var fds: [pollfd] = [
                pollfd(fd: wakeRead, events: Int16(POLLIN), revents: 0),
                pollfd(fd: listenFD, events: Int16(POLLIN), revents: 0),
            ]
            for connection in connections.values {
                var events = Int16(POLLIN)
                if !connection.outgoing.isEmpty { events |= Int16(POLLOUT) }
                fds.append(pollfd(fd: connection.fd, events: events, revents: 0))
            }
            let connectionEnd = fds.count
            var polledPanes: [UUID] = []
            for pane in panes.values {
                let events = pollEvents(for: pane)
                guard events != 0 else { continue }
                fds.append(pollfd(fd: pane.host.masterFD, events: events, revents: 0))
                polledPanes.append(pane.id)
            }

            let ready = poll(&fds, nfds_t(fds.count), pollTimeout(now: now))
            if ready < 0 {
                if errno == EINTR { continue }
                return "poll failed (errno \(errno))"
            }
            if fds[0].revents != 0 { drainWakePipe() }
            // 立ったままの POLLERR/POLLHUP/POLLNVAL は poll を即座に返し続けるので、残すと空回りする
            if fds[1].revents & Int16(POLLERR | POLLHUP | POLLNVAL) != 0 { return "listen socket failed" }
            if fds[1].revents & Int16(POLLIN) != 0 { acceptConnections() }
            for entry in fds[2..<connectionEnd] where entry.revents != 0 {
                guard let connection = connections[entry.fd] else { continue }
                if entry.revents & Int16(POLLNVAL) != 0 {
                    drop(connection)
                    continue
                }
                if entry.revents & Int16(POLLOUT) != 0 { flush(connection) }
                if connections[entry.fd] != nil, entry.revents & Int16(POLLIN | POLLHUP | POLLERR) != 0 {
                    readFrom(connection, buffer: &buffer)
                }
            }
            for (index, id) in polledPanes.enumerated() {
                let revents = fds[connectionEnd + index].revents
                if revents != 0 { serviceMaster(of: id, revents: revents, buffer: &buffer) }
            }
        }
    }

    private var isIdle: Bool {
        !shuttingDown && panes.isEmpty && !connections.values.contains { $0.kind == .control }
    }

    private func armIdleIfNeeded() {
        if isIdle, idleDeadline == nil { idleDeadline = clock.now.advanced(by: idleGraceDuration) }
    }

    private func pollTimeout(now: ContinuousClock.Instant) -> Int32 {
        var deadlines = Array(killDeadlines.values) + paneDeadlines()
        if let idleDeadline { deadlines.append(idleDeadline) }
        if let shutdownDeadline { deadlines.append(shutdownDeadline) }
        guard let next = deadlines.min() else { return -1 }
        let remaining = now.duration(to: next)
        if remaining <= .zero { return 0 }
        let (seconds, attoseconds) = remaining.components
        // 切り上げないと期限の直前で 0ms の poll を空回りする
        let millis = seconds * 1000 + (attoseconds + 999_999_999_999_999) / 1_000_000_000_000_000
        return Int32(clamping: millis)
    }

    private func drainWakePipe() {
        var buffer = [UInt8](repeating: 0, count: 64)
        while UnixSocket.read(wakeRead, &buffer) > 0 {}
    }

    private func acceptConnections() {
        while true {
            let fd = accept(listenFD, nil, nil)
            if fd < 0 {
                if errno == EINTR { continue }
                return
            }
            guard let peer = UnixSocket.peerUID(fd), peer == allowedUID else {
                log("refusing connection: peer uid \(UnixSocket.peerUID(fd).map(String.init) ?? "unknown")")
                UnixSocket.closeFD(fd)
                continue
            }
            UnixSocket.setCloseOnExec(fd)
            UnixSocket.setNonBlocking(fd)
            UnixSocket.setNoSigPipe(fd)
            connections[fd] = Connection(fd: fd)
        }
    }

    // MARK: - Connections

    private func readFrom(_ connection: Connection, buffer: inout [UInt8]) {
        while true {
            let n = UnixSocket.read(connection.fd, &buffer)
            if n > 0 {
                buffer.withUnsafeBytes { connection.decoder.append(UnsafeRawBufferPointer(rebasing: $0[0..<n])) }
                do {
                    while let frame = try connection.decoder.next() {
                        handle(frame, from: connection)
                        guard connections[connection.fd] != nil, !connection.closeAfterFlush else { return }
                    }
                } catch {
                    log("dropping connection: \(error)")
                    drop(connection)
                    return
                }
            } else if n == 0 {
                drop(connection)
                return
            } else {
                if errno == EINTR { continue }
                if errno != EAGAIN && errno != EWOULDBLOCK { drop(connection) }
                return
            }
        }
    }

    private func handle(_ frame: Frame, from connection: Connection) {
        switch connection.kind {
        case .pending:
            switch frame.kind {
            case .hello: handleHello(frame, from: connection)
            case .shutdown: beginShutdown()
            case .attach: handleAttach(frame, from: connection)
            default:
                log("dropping connection: unexpected first frame \(frame.type)")
                drop(connection)
            }
        case .control:
            handleControl(frame, from: connection)
        case .pane(let id):
            handlePaneFrame(frame, for: id)
        }
    }

    private func handleHello(_ frame: Frame, from connection: Connection) {
        guard let hello = try? frame.decode(HelloRequest.self) else {
            drop(connection)
            return
        }
        let reply = HelloReply(protocolVersion: ProtocolVersion.current, version: version, pid: getpid())
        send(try? Frame(.helloReply, json: reply), to: connection)
        guard hello.protocolVersion == ProtocolVersion.current else {
            log("rejecting \(hello.client): protocol \(hello.protocolVersion) != \(ProtocolVersion.current)")
            closeAfterFlush(connection)
            return
        }
        guard connections[connection.fd] != nil else { return }
        connection.kind = .control
        idleDeadline = nil
    }

    private func handleControl(_ frame: Frame, from connection: Connection) {
        switch frame.kind {
        case .list:
            handleList(from: connection)
        case .kill:
            guard let request = try? frame.decode(KillRequest.self) else { return drop(connection) }
            hangUp(request.pane)
        case .foreground:
            guard let request = try? frame.decode(ForegroundRequest.self) else { return drop(connection) }
            let pane = panes[request.pane]
            let pid = pane?.host.foregroundPID ?? 0
            send(try? Frame(.foregroundReply, json: ForegroundReply(pane: request.pane, pid: pid)), to: connection)
        case .notify:
            guard let request = try? frame.decode(NotifyRequest.self) else { return drop(connection) }
            handleNotify(request, from: connection)
        case .watch:
            guard let request = try? frame.decode(WatchRequest.self) else { return drop(connection) }
            handleWatch(request, from: connection)
        case .spawnListen:
            handleSpawnListen(from: connection)
        case .spawn:
            guard let request = try? frame.decode(SpawnRequest.self) else { return drop(connection) }
            handleSpawn(request, from: connection)
        case .spawnAnswer:
            guard let answer = try? frame.decode(SpawnAnswer.self) else { return drop(connection) }
            handleSpawnAnswer(answer, from: connection)
        case .shutdown:
            beginShutdown()
        case nil:
            // 新しい hui が足したメッセージ。protocol を上げずに済むよう読み飛ばす
            if !connection.loggedUnknownFrame {
                connection.loggedUnknownFrame = true
                log("ignoring unknown frame type \(frame.type) on control connection")
            }
        default:
            log("dropping control connection: unexpected frame \(frame.type)")
            drop(connection)
        }
    }

    private func handleList(from connection: Connection) {
        let infos = panes.values
            .map {
                PaneInfo(
                    pane: $0.id, cwd: $0.host.cwd, pid: $0.host.pid, status: $0.reportedStatus,
                    process: $0.processName, watching: $0.isWatching)
            }
            .sorted { $0.pane.uuidString < $1.pane.uuidString }
        send(try? Frame(.panes, json: PaneListReply(panes: infos)), to: connection)
    }

    private func handleNotify(_ request: NotifyRequest, from connection: Connection) {
        if let error = request.validationError() {
            send(try? Frame(.notifyReply, json: NotifyReply(delivered: 0, error: error)), to: connection)
            return
        }
        var delivered = 0
        if let event = try? Frame(.notifyEvent, json: NotifyEvent(request)) {
            for other in connections.values where other.kind == .control && other !== connection {
                send(event, to: other)
                delivered += 1
            }
        }
        send(try? Frame(.notifyReply, json: NotifyReply(delivered: delivered, error: nil)), to: connection)
    }

    /// 要求には必ず 1 つ paneWatch を返す。指定が変わったときだけ、他の hui の印も揃うよう全制御接続へ流す
    private func handleWatch(_ request: WatchRequest, from connection: Connection) {
        let event: PaneWatchEvent
        var changed = false
        var statusBefore: ProgramStatus?
        if let pane = panes[request.pane] {
            statusBefore = pane.reportedStatus
            if request.watch {
                switch pane.armWatch() {
                case .armed:
                    event = PaneWatchEvent(pane: pane.id, watching: true)
                    changed = true
                case .alreadyArmed:
                    event = PaneWatchEvent(pane: pane.id, watching: true)
                case .refused(let reason):
                    event = PaneWatchEvent(pane: pane.id, watching: false, refusal: reason)
                }
            } else {
                changed = pane.disarmWatch()
                event = PaneWatchEvent(pane: pane.id, watching: false)
            }
        } else {
            event = PaneWatchEvent(pane: request.pane, watching: false, refusal: "no such pane")
        }
        guard let frame = try? Frame(.paneWatch, json: event) else { return }
        if changed {
            broadcastToControlConnections(frame)
            if let pane = panes[request.pane], pane.reportedStatus != statusBefore { paneStatusDidChange(pane) }
        } else {
            send(frame, to: connection)
        }
    }

    private func beginShutdown() {
        guard !shuttingDown else { return }
        log("shutdown requested")
        shuttingDown = true
        idleDeadline = nil
        shutdownDeadline = clock.now.advanced(by: Self.killEscalation + Self.shutdownStragglerGrace)
        for id in panes.keys { hangUp(id) }
    }

    /// SIGHUP を送り、残っていれば killEscalation 後に SIGKILL
    private func hangUp(_ id: UUID) {
        guard let pane = panes[id] else {
            // 起こしたと答えた後、繋ぐ前に閉じられたワーカー
            spawns.workers[id] = nil
            return
        }
        pane.sendHangup()
        if killDeadlines[id] == nil { killDeadlines[id] = clock.now.advanced(by: Self.killEscalation) }
    }

    private func fireKillDeadlines(now: ContinuousClock.Instant) {
        for (id, deadline) in killDeadlines where deadline <= now {
            killDeadlines[id] = nil
            panes[id]?.sendKill()
        }
    }

    /// ペインが消えたときに呼ぶ。全制御接続へ paneExited を流す
    func paneDidExit(_ event: PaneExitedEvent) {
        panes[event.pane] = nil
        killDeadlines[event.pane] = nil
        spawnPaneDidExit(event.pane)
        guard let frame = try? Frame(.paneExited, json: event) else { return }
        broadcastToControlConnections(frame)
        armIdleIfNeeded()
    }

    func paneStatusDidChange(_ pane: ServerPane) {
        guard let frame = try? Frame(.paneStatus, json: PaneStatusEvent(pane: pane.id, status: pane.reportedStatus))
        else { return }
        broadcastToControlConnections(frame)
    }

    func paneProcessDidChange(_ pane: ServerPane) {
        guard let frame = try? Frame(.paneProcess, json: PaneProcessEvent(pane: pane.id, process: pane.processName))
        else { return }
        broadcastToControlConnections(frame)
    }

    /// 送り手のいない通知なので、huictl notify と違って除く接続は無い
    func commandDidFinish(_ pane: ServerPane, _ finished: FinishedCommand) {
        let title = NotifyText.clean(
            NotifyText.title(forFinishedCommand: finished.name, exitCode: finished.exitCode),
            maxBytes: NotifyRequest.maxTitleBytes)
        // 本文は空にしておくと、hui がペインの space とタブの名前を入れる
        let request = NotifyRequest(
            id: UUID(), pane: pane.id, title: title, subtitle: nil, body: "", sound: true,
            failed: NotifyText.failed(forFinishedCommandExitCode: finished.exitCode))
        if let frame = try? Frame(.notifyEvent, json: NotifyEvent(request)) { broadcastToControlConnections(frame) }
        if let frame = try? Frame(.paneWatch, json: PaneWatchEvent(pane: pane.id, watching: false)) {
            broadcastToControlConnections(frame)
        }
    }

    private func broadcastToControlConnections(_ frame: Frame) {
        for connection in connections.values where connection.kind == .control {
            send(frame, to: connection)
        }
    }

    func send(_ frame: Frame?, to connection: Connection) {
        guard let frame else { return }
        sendEncoded(frame.encoded, to: connection)
    }

    /// 送る形になっているバイト列を送る。送り待ちが無ければ積まずにそのまま send し、送れなかった残りだけを積む
    func sendEncoded(_ data: Data, to connection: Connection) {
        var sent = 0
        if connection.outgoing.isEmpty {
            guard let n = data.withUnsafeBytes({ Self.sendAvailable($0, to: connection.fd) }) else {
                drop(connection)
                return
            }
            sent = n
        }
        if sent < data.count { connection.outgoing.append(data[(data.startIndex + sent)...]) }
        flush(connection)
    }

    /// 詰まるまで送り、送れたバイト数を返す。相手が切れていれば nil
    private static func sendAvailable(_ bytes: UnsafeRawBufferPointer, to fd: Int32) -> Int? {
        var sent = 0
        while sent < bytes.count {
            let n = UnixSocket.send(fd, UnsafeRawBufferPointer(rebasing: bytes[sent...]))
            if n > 0 {
                sent += n
            } else if n < 0 && errno == EINTR {
                continue
            } else if n < 0 && (errno == EAGAIN || errno == EWOULDBLOCK) {
                break
            } else {
                return nil
            }
        }
        return sent
    }

    /// 再生は 10,000 行で送り待ちの上限を超えうるが、繋いだばかりの中継は読んでいる最中なので、再生のぶんは上限に足して切らない。
    /// 途中で送り待ちが空になると広げたぶんが戻ってしまうので、全部を積んでから送る
    func sendReplay(_ chunks: [Data], to connection: Connection) {
        let encoded = chunks.map { Frame(.output, payload: $0).encoded }
        connection.replayAllowance = encoded.reduce(0) { $0 + $1.count }
        for frame in encoded { connection.outgoing.append(frame) }
        flush(connection)
    }

    private func flush(_ connection: Connection) {
        guard let sent = connection.outgoing.withUnsafeBytes({ Self.sendAvailable($0, to: connection.fd) }) else {
            drop(connection)
            return
        }
        connection.outgoing.removeFirst(sent)
        if connection.outgoing.isEmpty {
            connection.replayAllowance = 0
            if connection.closeAfterFlush { drop(connection) }
        } else if connection.outgoing.count > Self.maxOutgoing + connection.replayAllowance {
            log("dropping connection: \(connection.outgoing.count) bytes unsent")
            drop(connection)
        }
    }

    func closeAfterFlush(_ connection: Connection) {
        connection.closeAfterFlush = true
        if connection.outgoing.isEmpty { drop(connection) }
    }

    func drop(_ connection: Connection) {
        guard connections.removeValue(forKey: connection.fd) != nil else { return }
        UnixSocket.closeFD(connection.fd)
        if case .pane(let id) = connection.kind, let pane = panes[id], pane.connection === connection {
            pane.connection = nil
        }
        spawnConnectionDidDrop(connection)
        armIdleIfNeeded()
    }

    /// 終わる直前に送り残しを一度だけ試す。読まない相手を待ちはしない
    private func flushBestEffort() {
        for connection in connections.values where !connection.outgoing.isEmpty {
            _ = connection.outgoing.withUnsafeBytes { UnixSocket.send(connection.fd, $0) }
        }
    }
}

final class Connection {
    enum Kind: Equatable {
        case pending
        case control
        case pane(UUID)
    }

    let fd: Int32
    var kind: Kind = .pending
    var decoder = FrameDecoder()
    var outgoing = Data()
    /// 繋ぎ直しの再生のぶん、送り待ちの上限を広げる。送り待ちが一度空になったら 0 に戻す
    var replayAllowance = 0
    var closeAfterFlush = false
    var loggedUnknownFrame = false

    init(fd: Int32) {
        self.fd = fd
    }
}

#if canImport(Darwin)
private func sysListen(_ fd: Int32, _ backlog: Int32) -> Int32 { Darwin.listen(fd, backlog) }
#else
private func sysListen(_ fd: Int32, _ backlog: Int32) -> Int32 { Glibc.listen(fd, backlog) }
#endif
