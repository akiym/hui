import Foundation
import HuiCore
import Testing

@testable import HuiDaemon
@testable import HuiServer

#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

private func firstIndex(of needle: [UInt8], in data: Data) -> Int? {
    let bytes = [UInt8](data)
    guard bytes.count >= needle.count else { return nil }
    return (0...(bytes.count - needle.count)).first { bytes[$0..<($0 + needle.count)].elementsEqual(needle) }
}

private let altScreenOn = Array("\u{1b}[?1049h".utf8)

/// 1 セルごとに 256 色の前景と背景を変えた 79 桁の行。再生がセルごとに SGR を持ち、大きくなる
private func styledLines(_ count: Int) -> Data {
    var out = Data()
    for line in 0..<count {
        for col in 0..<79 {
            out.append(Data("\u{1b}[38;5;\((line + col) % 256)m\u{1b}[48;5;\((line * 7 + col) % 256)m\(col % 10)".utf8))
        }
        out.append(Data("\u{1b}[0m\r\n".utf8))
    }
    return out
}

// 入力の echo と区別するため、出力の目印は $((…)) で shell に計算させる

@Suite(.serialized) struct AttachTests {
    @Test func attachWithZeroSizeIsRefusedWithoutCreatingAPane() async throws {
        try await withRelays { relays, client in
            let refused = relays.attach(UUID(), cols: 0, rows: 0)
            let code = try await refused.waitForExit()
            #expect(code == 1)
            let panes = try await client.list()
            #expect(panes.isEmpty)
            let reply = try await relays.attach(UUID()).waitForAttach()
            #expect(reply.pid > 0)
        }
    }

    @Test func attachCreatesPaneInCwdWithSpaces() async throws {
        let root = try shortTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let cwd = root.appendingPathComponent("a b'c").path
        try FileManager.default.createDirectory(atPath: cwd, withIntermediateDirectories: true)
        try await withRelays { relays, client in
            let pane = UUID()
            let relay = relays.attach(pane, cwd: cwd)
            let reply = try await relay.waitForAttach()
            #expect(reply.pid > 0)
            relay.type("pwd\n")
            try await relay.waitForOutput(cwd)
            // 前景プロセス名は huid が周期的に調べて後から埋めるので、list の時点で入っているかは決まらない
            let panes = try await client.list().map {
                var info = $0
                info.process = nil
                return info
            }
            #expect(panes == [PaneInfo(pane: pane, cwd: cwd, pid: reply.pid, watching: false)])
        }
    }

    @Test func reattachReplaysOutputAndKeepsPid() async throws {
        try await withRelays { relays, client in
            let pane = UUID()
            let first = relays.attach(pane)
            let created = try await first.waitForAttach()
            first.type("echo marker-$((40+2))\n")
            try await first.waitForOutput("marker-42")
            first.closeInput()
            #expect(try await first.waitForExit() == 0)

            let pid = try #require(try await client.list().first?.pid)
            #expect(pid == created.pid)

            let second = relays.attach(pane)
            let reply = try await second.waitForAttach()
            #expect(reply.pid == pid)
            try await second.waitForOutput("marker-42")
            // 繋ぎ直した中継でもシェルが使える
            second.type("echo again-$((1+1))\n")
            try await second.waitForOutput("again-2")
        }
    }

    @Test func reattachAtSameSizeDoesNotSignalTheShell() async throws {
        try await withRelays { relays, _ in
            let pane = UUID()
            let first = relays.attach(pane, cols: 80, rows: 24)
            _ = try await first.waitForAttach()
            first.type("trap 'echo winch-$((40+2))' WINCH\n")
            first.type("echo armed-$((1+1))\n")
            try await first.waitForOutput("armed-2")
            first.closeInput()
            #expect(try await first.waitForExit() == 0)

            let second = relays.attach(pane, cols: 80, rows: 24)
            _ = try await second.waitForAttach()
            second.type("echo after-$((2+3))\n")
            try await second.waitForOutput("after-5")
            second.type("echo end-$((3+4))\n")
            try await second.waitForOutput("end-7")
            // trap はコマンドの区切りで走るので、2 つ目のコマンドの出力までに印が無ければ SIGWINCH は届いていない
            #expect(!second.text.contains("winch-42"))
        }
    }

    @Test func reattachAtNewSizeResizesThePty() async throws {
        try await withRelays { relays, _ in
            let pane = UUID()
            let first = relays.attach(pane, cols: 80, rows: 24)
            _ = try await first.waitForAttach()
            first.closeInput()
            #expect(try await first.waitForExit() == 0)

            let second = relays.attach(pane, cols: 100, rows: 30)
            _ = try await second.waitForAttach()
            second.type("stty size\n")
            try await second.waitForOutput("30 100")
            second.relay.sendResize(cols: 90, rows: 25)
            second.type("stty size\n")
            try await second.waitForOutput("25 90")
        }
    }

    @Test func reattachRestoresPrimaryThenAltScreen() async throws {
        try await withRelays { relays, _ in
            let pane = UUID()
            let first = relays.attach(pane)
            _ = try await first.waitForAttach()
            first.type("echo primary-$((40+2))\n")
            try await first.waitForOutput("primary-42")
            first.type("printf '\\033[?1049h'; echo alt-$((40+3))\n")
            try await first.waitForOutput("alt-43")
            first.closeInput()
            #expect(try await first.waitForExit() == 0)

            let second = relays.attach(pane)
            _ = try await second.waitForAttach()
            try await second.waitForOutput("alt-43")
            let replayed = second.output
            #expect(occurrences(of: altScreenOn, in: replayed) == 1)
            let primary = firstIndex(of: Array("primary-42".utf8), in: replayed)
            let switched = firstIndex(of: altScreenOn, in: replayed)
            let alt = firstIndex(of: Array("alt-43".utf8), in: replayed)
            #expect(primary != nil && switched != nil && alt != nil)
            if let primary, let switched, let alt {
                #expect(primary < switched)
                #expect(switched < alt)
            }
        }
    }

    @Test func replayUsesRequestedSize() throws {
        let command = ShellCommand.make(
            command: ["/bin/sh", "-c", "read line"], integration: .none, env: ["PATH": "/usr/bin:/bin"],
            loginShell: "/bin/sh", home: "/tmp", fileExists: { _ in false })
        let host = try PaneHost(
            id: UUID(), cwd: "/tmp", command: command, cols: 80, rows: 24, home: "/tmp", helper: builtExecutable("huid")
        )
        let pane = try ServerPane(host: host, scrollbackLines: ServerPane.defaultScrollbackLines, helperName: "huid")
        defer {
            pane.host.sendKill()
            pane.host.close()
        }
        pane.record(Data(String(repeating: "x", count: 100).utf8))
        let chunks = pane.replay(cols: 40, rows: 10)
        #expect(pane.terminal.size == (40, 10))
        #expect(!chunks.isEmpty)
    }

    @Test func replayEndsWithTheUnfinishedSequence() throws {
        let command = ShellCommand.make(
            command: ["/bin/sh", "-c", "read line"], integration: .none, env: ["PATH": "/usr/bin:/bin"],
            loginShell: "/bin/sh", home: "/tmp", fileExists: { _ in false })
        let host = try PaneHost(
            id: UUID(), cwd: "/tmp", command: command, cols: 80, rows: 24, home: "/tmp", helper: builtExecutable("huid")
        )
        let pane = try ServerPane(host: host, scrollbackLines: ServerPane.defaultScrollbackLines, helperName: "huid")
        defer {
            pane.host.sendKill()
            pane.host.close()
        }
        pane.record(Data("abc\u{1b}[38;5;1".utf8))
        let chunks = pane.replay(cols: 80, rows: 24)
        #expect(chunks.last == Data("\u{1b}[38;5;1".utf8))
    }

    @Test func largeReplayIsSplitIntoFrames() throws {
        let command = ShellCommand.make(
            command: ["/bin/sh", "-c", "read line"], integration: .none, env: ["PATH": "/usr/bin:/bin"],
            loginShell: "/bin/sh", home: "/tmp", fileExists: { _ in false })
        let host = try PaneHost(
            id: UUID(), cwd: "/tmp", command: command, cols: 80, rows: 24, home: "/tmp", helper: builtExecutable("huid")
        )
        let pane = try ServerPane(host: host, scrollbackLines: ServerPane.defaultScrollbackLines, helperName: "huid")
        defer {
            pane.host.sendKill()
            pane.host.close()
        }
        pane.record(styledLines(3_000) + Data("\u{1b}[1".utf8))
        let chunks = pane.replay(cols: 80, rows: 24)
        let state = pane.terminal.replay()
        #expect(state.count > Server.maxOutgoing)
        #expect(chunks.allSatisfy { $0.count <= ServerPane.replayChunkBytes })
        #expect(chunks.last == Data("\u{1b}[1".utf8))
        #expect(Data(chunks.dropLast().joined()) == state)
    }

    @Test func reattachDeliversReplayLargerThanTheSendLimit() async throws {
        let root = try shortTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("styled").path
        try (Data("first-marker\r\n".utf8) + styledLines(3_000)).write(to: URL(fileURLWithPath: file))
        try await withRelays { relays, _ in
            let pane = UUID()
            let first = relays.attach(pane)
            _ = try await first.waitForAttach()
            first.type("cat '\(file)'; echo printed-$((3+4))\n")
            try await first.waitForOutput("printed-7", seconds: 20)
            first.closeInput()
            #expect(try await first.waitForExit() == 0)

            let second = relays.attach(pane)
            _ = try await second.waitForAttach()
            second.type("echo after-$((4+4))\n")
            try await second.waitForOutput("after-8", seconds: 20)
            #expect(second.output.count > Server.maxOutgoing)
            #expect(second.text.contains("first-marker"))
        }
    }

    @Test func reattachSwitchesToAltScreenOnce() async throws {
        try await withRelays { relays, _ in
            let pane = UUID()
            let first = relays.attach(pane)
            _ = try await first.waitForAttach()
            first.type("printf '\\033[?1049h'\n")
            try await waitUntil("alt screen output") { occurrences(of: altScreenOn, in: first.output) == 1 }
            first.closeInput()
            #expect(try await first.waitForExit() == 0)

            let second = relays.attach(pane)
            _ = try await second.waitForAttach()
            second.type("echo done-$((2+3))\n")
            try await second.waitForOutput("done-5")
            #expect(occurrences(of: altScreenOn, in: second.output) == 1)
        }
    }

    @Test func secondAttachReplacesFirst() async throws {
        try await withRelays { relays, _ in
            let pane = UUID()
            let first = relays.attach(pane)
            let firstReply = try await first.waitForAttach()
            let second = relays.attach(pane)
            let reply = try await second.waitForAttach()
            #expect(reply.pid == firstReply.pid)
            #expect(try await first.waitForExit() == 1)
            #expect(first.text.contains("[hui: session server disconnected]\r\n"))
            second.type("echo ok-$((1+2))\n")
            try await second.waitForOutput("ok-3")
            #expect(!first.text.contains("ok-3"))
        }
    }

    @Test func shellExitDeliversExitedAndPaneExited() async throws {
        try await withRelays { relays, client in
            let exited = Box<[PaneExitedEvent]>([])
            client.onPaneExited = { event in exited.value.append(event) }
            let pane = UUID()
            let relay = relays.attach(pane)
            _ = try await relay.waitForAttach()
            relay.type("exit 3\n")
            #expect(try await relay.waitForExit() == 3)
            try await waitUntil("paneExited") { !exited.value.isEmpty }
            #expect(exited.value.map(\.pane) == [pane])
            #expect(exited.value.first?.status == .exited(3))
            #expect(try await client.list().isEmpty)
        }
    }

    @Test func killEndsPaneAndRelay() async throws {
        try await withRelays { relays, client in
            let exited = Box<[PaneExitedEvent]>([])
            client.onPaneExited = { event in exited.value.append(event) }
            let pane = UUID()
            let relay = relays.attach(pane)
            let reply = try await relay.waitForAttach()
            relay.type("sleep 30\n")
            try await waitForForeground(client, pane) { $0 != reply.pid && $0 > 0 }
            try await client.kill(pane)
            #expect(try await relay.waitForExit() == 128 + SIGHUP)
            try await waitUntil("paneExited") { !exited.value.isEmpty }
            #expect(exited.value.first?.pane == pane)
            #expect(exited.value.first?.status == .signaled(SIGHUP))
            #expect(try await client.list().isEmpty)
        }
    }

    @Test func foregroundPidFollowsForegroundJob() async throws {
        try await withRelays { relays, client in
            let pane = UUID()
            let relay = relays.attach(pane)
            let reply = try await relay.waitForAttach()
            #expect(try await client.foregroundPID(of: pane) == reply.pid)
            relay.type("sleep 30\n")
            try await waitForForeground(client, pane) { $0 != reply.pid && $0 > 0 }
        }
    }

    @Test func detachedPaneKeepsDrainingOutput() async throws {
        let root = try shortTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let done = root.appendingPathComponent("done").path
        try await withRelays { relays, _ in
            let pane = UUID()
            let first = relays.attach(pane)
            _ = try await first.waitForAttach()
            first.type("yes | head -c 1000000; echo drained-$((5+5)); touch '\(done)'\n")
            first.closeInput()
            #expect(try await first.waitForExit() == 0)
            // 誰も繋いでいない間に server が master を読まなければ head が書き込みで止まり、done は作られない
            try await waitUntil("pipeline finishes while detached") { FileManager.default.fileExists(atPath: done) }

            let second = relays.attach(pane)
            _ = try await second.waitForAttach()
            try await second.waitForOutput("drained-10")
        }
    }

    @Test func resizeReachesShell() async throws {
        try await withRelays { relays, _ in
            let relay = relays.attach(UUID())
            _ = try await relay.waitForAttach()
            relay.relay.sendResize(cols: 100, rows: 30)
            relay.type("stty size\n")
            try await relay.waitForOutput("30 100")
        }
    }

    @Test func freshPaneStartsAtRequestedSize() async throws {
        try await withRelays { relays, _ in
            let relay = relays.attach(UUID(), cols: 100, rows: 30)
            _ = try await relay.waitForAttach()
            relay.type("stty size\n")
            try await relay.waitForOutput("30 100")
        }
    }

    @Test func reattachDoesNotReplayQueries() async throws {
        try await withRelays { relays, _ in
            let pane = UUID()
            let first = relays.attach(pane)
            _ = try await first.waitForAttach()
            first.type("printf '\\033[c'; echo asked-$((1+1))\n")
            try await first.waitForOutput("asked-2")
            first.closeInput()
            #expect(try await first.waitForExit() == 0)

            let second = relays.attach(pane)
            _ = try await second.waitForAttach()
            try await second.waitForOutput("asked-2")
            let replayed = second.output
            // 再生は画面の状態から作るので、昔の問い合わせは入らない
            #expect(occurrences(of: Array("\u{1b}[c".utf8), in: replayed) == 0)
            second.type("echo clean-$((2+2))\n")
            try await second.waitForOutput("clean-4")
            let after = String(decoding: second.output.dropFirst(replayed.count), as: UTF8.self)
            #expect(!after.contains("62;22c"))
            #expect(!after.contains("[0n"))
        }
    }

    @Test func reattachReplayHasNoSentinel() async throws {
        try await withRelays { relays, _ in
            let pane = UUID()
            let first = relays.attach(pane)
            _ = try await first.waitForAttach()
            first.type("echo ready-$((5+5))\n")
            try await first.waitForOutput("ready-10")
            first.closeInput()
            #expect(try await first.waitForExit() == 0)

            let second = relays.attach(pane)
            _ = try await second.waitForAttach()
            try await second.waitForOutput("ready-10")
            second.type("echo clean-$((3+3))\n")
            try await second.waitForOutput("clean-6")
            #expect(occurrences(of: Array("\u{1b}[5n".utf8), in: second.output) == 0)
        }
    }

    @Test func relayForwardsInputUnchangedAfterReattach() async throws {
        try await withRelays { relays, _ in
            let pane = UUID()
            let first = relays.attach(pane)
            _ = try await first.waitForAttach()
            first.type("echo ready-$((1+1))\n")
            try await first.waitForOutput("ready-2")
            first.closeInput()
            #expect(try await first.waitForExit() == 0)

            let second = relays.attach(pane)
            _ = try await second.waitForAttach()
            try await second.waitForOutput("ready-2")
            // 端末の返事に見えるバイト列も、打鍵と同じようにそのままプログラムへ届く。echo を切った cat -v に見せる
            second.type("stty -echo; echo ready-$((2+2)); cat -v\n")
            try await second.waitForOutput("ready-4")
            second.type("\u{1b}[0nok-$((1+2))\n")
            try await second.waitForOutput("^[[0nok-$((1+2))")
        }
    }

    @Test func reattachDoesNotReplayClipboardWrites() async throws {
        try await withRelays { relays, _ in
            let pane = UUID()
            let first = relays.attach(pane)
            _ = try await first.waitForAttach()
            first.type("printf '\\033]52;c;aGk=\\007'; echo copied-$((1+5))\n")
            try await first.waitForOutput("copied-6")
            #expect(occurrences(of: Array("\u{1b}]52;".utf8), in: first.output) == 1)
            first.closeInput()
            #expect(try await first.waitForExit() == 0)

            let second = relays.attach(pane)
            _ = try await second.waitForAttach()
            try await second.waitForOutput("copied-6")
            second.type("echo sync-$((2+2))\n")
            try await second.waitForOutput("sync-4")
            #expect(occurrences(of: Array("\u{1b}]52;".utf8), in: second.output) == 0)
        }
    }

    @Test func connectFailureReturnsOne() async throws {
        let root = try shortTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let request = AttachRequest(
            pane: UUID(), cwd: "/tmp", env: [:], command: ["/bin/sh"], shellIntegration: .none, cols: 80, rows: 24)
        let relay = RelayHarness(socketPath: root.appendingPathComponent("none.sock").path, request: request)
        let started = Date()
        #expect(try await relay.waitForExit() == 1)
        // 繋がらなくても connectTimeout の間は再試行する
        #expect(Date().timeIntervalSince(started) >= 1.5)
        await relay.tearDown()
    }

    @Test func shutdownEndsAttachedPanes() async throws {
        try await withRelays { relays, client in
            let relay = relays.attach(UUID())
            _ = try await relay.waitForAttach()
            relay.type("sleep 30\n")
            try await client.shutdown()
            let code = try await relay.waitForExit()
            #expect(code == 128 + SIGHUP)
        }
    }

    @Test func childExitIsNoticedWhileGrandchildHoldsTerminal() async throws {
        try await withRelays { relays, client in
            let exited = Box<[PaneExitedEvent]>([])
            client.onPaneExited = { event in exited.value.append(event) }
            let request = AttachRequest(
                pane: UUID(), cwd: "/tmp", env: ["PATH": "/usr/bin:/bin"],
                command: ["/bin/sh", "-c", "trap '' HUP; sleep 30 & echo bg=$!; exit 4"],
                shellIntegration: .none, cols: 80, rows: 24)
            let relay = relays.attach(request)
            // 孫の sleep が slave を開いたままなので master は EOF にならない
            #expect(try await relay.waitForExit() == 4)
            let pid = relay.text.split(separator: "\n").first { $0.hasPrefix("bg=") }
                .flatMap { Int32($0.dropFirst(3).trimmingCharacters(in: .whitespacesAndNewlines)) }
            if let pid { kill(pid, SIGKILL) }
            #expect(pid != nil)
            try await waitUntil("paneExited") { !exited.value.isEmpty }
            #expect(exited.value.first?.status == .exited(4))
        }
    }
}

private func waitForForeground(_ client: ServerClient, _ pane: UUID, _ condition: @escaping (pid_t) -> Bool)
    async throws
{
    try await pollUntil("foreground pid of \(pane)") { condition(try await client.foregroundPID(of: pane)) }
}
