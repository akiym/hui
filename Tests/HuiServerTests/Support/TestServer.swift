import Foundation

@testable import HuiDaemon
@testable import HuiServer

/// 失敗しても server のスレッドを残さないよう、本体の成否にかかわらず止めて終わるのを待つ
func withTestServer(
    scrollbackLines: Int = ServerPane.defaultScrollbackLines,
    idleGrace: Duration = Server.idleGrace,
    paneIsolation: PaneIsolation = .none,
    paneStub: URL? = nil,
    panePIDTimeout: Duration = .seconds(1),
    prepare: (ServerPaths) throws -> Void = { _ in },
    _ body: (ServerPaths, Server, Thread) async throws -> Void
) async throws {
    let root = try shortTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let paths = ServerPaths(directory: root.appendingPathComponent("state"))
    try prepare(paths)
    let server = try Server(
        paths: paths, version: "test", scrollbackLines: scrollbackLines, idleGrace: idleGrace,
        helper: builtExecutable("huid"), paneIsolation: paneIsolation, paneStub: paneStub,
        panePIDTimeout: panePIDTimeout)
    let thread = Thread { server.run() }
    thread.start()
    var failure: Error?
    do { try await body(paths, server, thread) } catch { failure = error }
    await ServerClient.shutdownIfRunning(socketPath: paths.socket.path)
    try await waitUntil("server thread exits") { thread.isFinished }
    if let failure { throw failure }
}
