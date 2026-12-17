import Foundation
import Testing

@testable import HuiDaemon
@testable import HuiServer

@Suite(.serialized) struct ServerTests {
    private func withServer(
        idleGrace: Duration = Server.idleGrace,
        prepare: (ServerPaths) throws -> Void = { _ in },
        _ body: (ServerPaths, Server, Thread) async throws -> Void
    ) async throws {
        try await withTestServer(idleGrace: idleGrace, prepare: prepare, body)
    }

    @Test func helloListShutdown() async throws {
        try await withServer { paths, server, thread in
            let client = try await ServerClient.connect(socketPath: paths.socket.path, client: "test-client")
            #expect(client.serverVersion == "test")
            #expect(client.serverPID == getpid())
            #expect(try await client.list().isEmpty)
            #expect(server.paneCount == 0)
            try await client.shutdown()
            try await waitUntil("server thread exits") { thread.isFinished }
            #expect(!FileManager.default.fileExists(atPath: paths.socket.path))
        }
    }

    @Test func unknownPaneRequestsAreHarmless() async throws {
        try await withServer { paths, _, _ in
            let client = try await ServerClient.connect(socketPath: paths.socket.path, client: "test-client")
            defer { client.close() }
            let pane = UUID()
            try await client.kill(pane)
            #expect(try await client.foregroundPID(of: pane) == 0)
            #expect(try await client.list().isEmpty)
        }
    }

    @Test func concurrentRequestsGetTheirOwnReplies() async throws {
        try await withServer { paths, _, _ in
            let client = try await ServerClient.connect(socketPath: paths.socket.path, client: "test-client")
            defer { client.close() }
            let panes = (0..<20).map { _ in UUID() }
            try await withThrowingTaskGroup(of: Void.self) { group in
                for pane in panes {
                    group.addTask {
                        let pid = try await client.foregroundPID(of: pane)
                        #expect(pid == 0)
                    }
                    group.addTask {
                        let panes = try await client.list()
                        #expect(panes.isEmpty)
                    }
                }
                try await group.waitForAll()
            }
        }
    }

    @Test func secondServerOnSamePathFails() async throws {
        try await withServer { paths, _, _ in
            #expect(throws: ServerError.self) {
                try Server(paths: paths, version: "test", helper: builtExecutable("huid"))
            }
            // 負けた側が socket を消していないこと
            let client = try await ServerClient.connect(socketPath: paths.socket.path, client: "x")
            client.close()
        }
    }

    @Test func protocolMismatchIsReported() async throws {
        try await withServer { paths, _, _ in
            await #expect(throws: ServerClientError.protocolMismatch(server: ProtocolVersion.current)) {
                _ = try await ServerClient.connect(socketPath: paths.socket.path, client: "x", protocolVersion: 99)
            }
        }
    }

    @Test func shutdownIfRunningStopsServerWithoutHello() async throws {
        try await withServer { paths, _, thread in
            await ServerClient.shutdownIfRunning(socketPath: paths.socket.path)
            try await waitUntil("server thread exits") { thread.isFinished }
            await ServerClient.shutdownIfRunning(socketPath: paths.socket.path)  // 無ければ何もしない
        }
    }

    @Test func connectFailsWithoutServer() async throws {
        let root = try shortTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let path = root.appendingPathComponent("none.sock").path
        await #expect(throws: ServerClientError.connectionFailed(ENOENT)) {
            _ = try await ServerClient.connect(socketPath: path, client: "x")
        }
    }

    @Test func helloTimesOutWhenServerNeverAnswers() async throws {
        let root = try shortTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let path = root.appendingPathComponent("mute.sock").path
        let fd = try listeningSocket(at: path)
        defer { UnixSocket.closeFD(fd) }
        let started = ContinuousClock.now
        await #expect(throws: ServerClientError.timeout) {
            _ = try await ServerClient.connect(socketPath: path, client: "x")
        }
        let elapsed = ContinuousClock.now - started
        #expect(elapsed >= ServerClient.helloTimeout && elapsed < ServerClient.helloTimeout + .seconds(1))
    }

    @Test func unknownControlFrameIsSkipped() async throws {
        try await withServer { paths, _, _ in
            let (fd, error) = UnixSocket.connect(path: paths.socket.path)
            try #require(fd >= 0, "connect failed: \(error)")
            defer { UnixSocket.closeFD(fd) }
            let hello = try Frame(.hello, json: HelloRequest(protocolVersion: ProtocolVersion.current, client: "x"))
            #expect(
                UnixSocket.sendAll(
                    fd, hello.encoded + Frame(type: 200, payload: Data("{}".utf8)).encoded + Frame(.list).encoded))
            var decoder = FrameDecoder()
            var kinds: [FrameType?] = []
            var buffer = [UInt8](repeating: 0, count: 4096)
            while kinds.count < 2 {
                var entry = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
                try #require(poll(&entry, 1, 5000) == 1, "no reply")
                let n = UnixSocket.read(fd, &buffer)
                try #require(n > 0, "server closed the connection")
                decoder.append(Data(buffer[0..<n]))
                while let frame = try decoder.next() { kinds.append(frame.kind) }
            }
            #expect(kinds == [.helloReply, .panes])
        }
    }

    @Test func clientSkipsUnknownFrameBeforeReply() async throws {
        var fds: [Int32] = [-1, -1]
        #if canImport(Darwin)
        try #require(socketpair(AF_UNIX, SOCK_STREAM, 0, &fds) == 0)
        #else
        try #require(socketpair(AF_UNIX, Int32(SOCK_STREAM.rawValue), 0, &fds) == 0)
        #endif
        defer { UnixSocket.closeFD(fds[1]) }
        let channel = ClientChannel(fd: fds[0], callbackQueue: DispatchQueue(label: "unknown-frame"))
        channel.start()
        defer { channel.close() }
        let peer = fds[1]
        let frames =
            try Frame(type: 200, payload: Data()).encoded + Frame(.panes, json: PaneListReply(panes: [])).encoded
        let fake = Thread {
            var buffer = [UInt8](repeating: 0, count: 4096)
            guard UnixSocket.read(peer, &buffer) > 0 else { return }
            _ = UnixSocket.sendAll(peer, frames)
        }
        fake.start()
        let reply = try await channel.request(Frame(.list), expecting: .panes)
        #expect(try reply.decode(PaneListReply.self).panes.isEmpty)
    }

    @Test func paneStatusPushIsRoutedWithoutAnsweringARequest() async throws {
        var fds: [Int32] = [-1, -1]
        #if canImport(Darwin)
        try #require(socketpair(AF_UNIX, SOCK_STREAM, 0, &fds) == 0)
        #else
        try #require(socketpair(AF_UNIX, Int32(SOCK_STREAM.rawValue), 0, &fds) == 0)
        #endif
        defer { UnixSocket.closeFD(fds[1]) }
        let queue = DispatchQueue(label: "pane-status")
        let channel = ClientChannel(fd: fds[0], callbackQueue: queue)
        let (stream, continuation) = AsyncStream.makeStream(of: PaneStatusEvent.self)
        channel.onPaneStatus = { continuation.yield($0) }
        channel.start()
        defer { channel.close() }
        let peer = fds[1]
        let event = PaneStatusEvent(pane: UUID(), status: ProgramStatus(state: "working", since: 7))
        let undecodable = Frame(.paneStatus, payload: Data("{".utf8))
        let push = try Frame(.paneStatus, json: event)
        let listReply = try Frame(.panes, json: PaneListReply(panes: []))
        let frames = undecodable.encoded + push.encoded + listReply.encoded
        let fake = Thread {
            var buffer = [UInt8](repeating: 0, count: 4096)
            guard UnixSocket.read(peer, &buffer) > 0 else { return }
            _ = UnixSocket.sendAll(peer, frames)
        }
        fake.start()
        let reply = try await channel.request(Frame(.list), expecting: .panes)
        #expect(try reply.decode(PaneListReply.self).panes.isEmpty)
        // 読み取りスレッドは通知を返事より先に queue へ積むので、queue が空になれば配り終わっている
        queue.sync {}
        continuation.finish()
        var received: [PaneStatusEvent] = []
        for await item in stream { received.append(item) }
        #expect(received == [event])
    }

    @Test func paneProcessPushIsRoutedWithoutAnsweringARequest() async throws {
        var fds: [Int32] = [-1, -1]
        #if canImport(Darwin)
        try #require(socketpair(AF_UNIX, SOCK_STREAM, 0, &fds) == 0)
        #else
        try #require(socketpair(AF_UNIX, Int32(SOCK_STREAM.rawValue), 0, &fds) == 0)
        #endif
        defer { UnixSocket.closeFD(fds[1]) }
        let queue = DispatchQueue(label: "pane-process")
        let channel = ClientChannel(fd: fds[0], callbackQueue: queue)
        let (stream, continuation) = AsyncStream.makeStream(of: PaneProcessEvent.self)
        channel.onPaneProcess = { continuation.yield($0) }
        channel.start()
        defer { channel.close() }
        let peer = fds[1]
        let event = PaneProcessEvent(pane: UUID(), process: "less")
        let undecodable = Frame(.paneProcess, payload: Data("{".utf8))
        let push = try Frame(.paneProcess, json: event)
        let listReply = try Frame(.panes, json: PaneListReply(panes: []))
        let frames = undecodable.encoded + push.encoded + listReply.encoded
        let fake = Thread {
            var buffer = [UInt8](repeating: 0, count: 4096)
            guard UnixSocket.read(peer, &buffer) > 0 else { return }
            _ = UnixSocket.sendAll(peer, frames)
        }
        fake.start()
        let reply = try await channel.request(Frame(.list), expecting: .panes)
        #expect(try reply.decode(PaneListReply.self).panes.isEmpty)
        // 読み取りスレッドは通知を返事より先に queue へ積むので、queue が空になれば配り終わっている
        queue.sync {}
        continuation.finish()
        var received: [PaneProcessEvent] = []
        for await item in stream { received.append(item) }
        #expect(received == [event])
    }

    @Test func unexpectedFirstFrameClosesConnection() async throws {
        try await withServer { paths, _, _ in
            let (fd, error) = UnixSocket.connect(path: paths.socket.path)
            try #require(fd >= 0, "connect failed: \(error)")
            defer { UnixSocket.closeFD(fd) }
            #expect(UnixSocket.sendAll(fd, Frame(.list).encoded))
            // 退行で切られなくなってもスイートが止まらないよう、待つのは数秒まで
            var entry = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            try #require(poll(&entry, 1, 5000) == 1, "server did not close the connection")
            var buffer = [UInt8](repeating: 0, count: 16)
            #expect(UnixSocket.read(fd, &buffer) == 0)
        }
    }

    @Test func peerUIDIsTheConnectingUser() async throws {
        try await withServer { paths, _, _ in
            let (fd, error) = UnixSocket.connect(path: paths.socket.path)
            try #require(fd >= 0, "connect failed: \(error)")
            defer { UnixSocket.closeFD(fd) }
            #expect(UnixSocket.peerUID(fd) == getuid())
        }
    }

    @Test func connectionFromAnotherUserIsClosedBeforeAnyFrame() async throws {
        let root = try shortTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = ServerPaths(directory: root.appendingPathComponent("state"))
        // 別ユーザーとしては繋げないので、huid の側に「許す uid」を自分以外で渡す
        let server = try Server(
            paths: paths, version: "test", startupGrace: .seconds(2), helper: builtExecutable("huid"),
            allowedUID: getuid() &+ 1)
        let thread = Thread { server.run() }
        thread.start()
        let (fd, error) = UnixSocket.connect(path: paths.socket.path)
        try #require(fd >= 0, "connect failed: \(error)")
        defer { UnixSocket.closeFD(fd) }
        // shutdown は hello 無しでも通るフレーム。届く前に切られていれば huid は止まらず、起動後の猶予で idle として終わる
        _ = UnixSocket.sendAll(fd, Frame(.shutdown).encoded)
        var entry = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        try #require(poll(&entry, 1, 5000) == 1, "server did not close the connection")
        var buffer = [UInt8](repeating: 0, count: 16)
        #expect(UnixSocket.read(fd, &buffer) <= 0)
        try await Task.sleep(for: .milliseconds(300))
        #expect(!thread.isFinished)
        try await waitUntil(seconds: 10, "startup grace exit") { thread.isFinished }
    }

    @Test func replacesStaleSocketAndRestrictsPermissions() async throws {
        let leaveStaleSocket: (ServerPaths) throws -> Void = { paths in
            try paths.ensureDirectory()
            try Data("stale".utf8).write(to: paths.socket)
        }
        try await withServer(prepare: leaveStaleSocket) { paths, _, _ in
            let attributes = try FileManager.default.attributesOfItem(atPath: paths.socket.path)
            #expect(attributes[.type] as? FileAttributeType == .typeSocket)
            #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600)
        }
    }

    @Test func exitsWhenIdleAfterLastClientLeaves() async throws {
        try await withServer(idleGrace: .milliseconds(200)) { paths, _, thread in
            let client = try await ServerClient.connect(socketPath: paths.socket.path, client: "x")
            try await Task.sleep(for: .milliseconds(400))
            #expect(!thread.isFinished)  // 制御接続がある間は終わらない
            client.close()
            try await waitUntil("idle exit") { thread.isFinished }
            #expect(!FileManager.default.fileExists(atPath: paths.socket.path))
        }
    }

    @Test func exitsWhenNobodyConnectsAfterStartup() async throws {
        let root = try shortTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = ServerPaths(directory: root.appendingPathComponent("state"))
        let server = try Server(
            paths: paths, version: "test", startupGrace: .milliseconds(200), helper: builtExecutable("huid"))
        let thread = Thread { server.run() }
        thread.start()
        do {
            try await waitUntil(seconds: 5, "startup grace exit") { thread.isFinished }
        } catch {
            await ServerClient.shutdownIfRunning(socketPath: paths.socket.path)
            throw error
        }
    }

    @Test func peerCloseNotifiesAndFailsLaterRequests() async throws {
        try await withServer { paths, _, thread in
            let client = try await ServerClient.connect(
                socketPath: paths.socket.path, client: "x", callbackQueue: DispatchQueue(label: "test"))
            let notified = Box(false)
            client.onDisconnect = { notified.value = true }
            // 別の接続から止めると、こちらは相手から切られた扱いになる
            await ServerClient.shutdownIfRunning(socketPath: paths.socket.path)
            try await waitUntil("server thread exits") { thread.isFinished }
            try await waitUntil("onDisconnect") { notified.value }
            await #expect(throws: ServerClientError.disconnected) { _ = try await client.list() }
        }
    }
}
