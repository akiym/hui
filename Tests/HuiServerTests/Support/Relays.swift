import Foundation
import Testing

@testable import HuiDaemon
@testable import HuiServer

final class Relays: @unchecked Sendable {
    private let lock = NSLock()
    private var all: [RelayHarness] = []
    let paths: ServerPaths

    init(paths: ServerPaths) { self.paths = paths }

    func attach(
        _ pane: UUID, cwd: String = "/tmp", env: [String: String] = ["PATH": "/usr/bin:/bin", "PS1": "$ "],
        cols: UInt16 = 80, rows: UInt16 = 24
    ) -> RelayHarness {
        attach(
            AttachRequest(
                pane: pane, cwd: cwd, env: env, command: ["/bin/sh"], shellIntegration: .none, cols: cols, rows: rows))
    }

    func attach(_ request: AttachRequest) -> RelayHarness {
        let harness = RelayHarness(socketPath: paths.socket.path, request: request)
        lock.withLock { all.append(harness) }
        return harness
    }

    func tearDown() async {
        for harness in lock.withLock({ all }) { await harness.tearDown() }
    }
}

func withRelays(
    scrollbackLines: Int = ServerPane.defaultScrollbackLines,
    paneIsolation: PaneIsolation = .none,
    paneStub: URL? = nil,
    panePIDTimeout: Duration = .seconds(1),
    _ body: (Relays, ServerClient) async throws -> Void
) async throws {
    var relays: Relays?
    do {
        try await withTestServer(
            scrollbackLines: scrollbackLines, paneIsolation: paneIsolation, paneStub: paneStub,
            panePIDTimeout: panePIDTimeout
        ) { paths, _, _ in
            let made = Relays(paths: paths)
            relays = made
            let client = try await connect(paths)
            defer { client.close() }
            try await body(made, client)
        }
    } catch {
        await relays?.tearDown()
        throw error
    }
    await relays?.tearDown()
}

func listedStatus(_ client: ServerClient, _ pane: UUID) async throws -> ProgramStatus? {
    try #require(try await client.list().first { $0.pane == pane }).status
}
