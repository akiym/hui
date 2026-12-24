import AppKit
import HuiCore
import HuiServer
import Testing

@testable import hui

@MainActor @Suite(.serialized, .timeLimit(.minutes(2)))
struct WorkerApprovalTests {
    private func request(from pane: PaneID, dir: String = NSTemporaryDirectory(), prompt: String = "do it")
        -> SpawnRequest
    {
        SpawnRequest(id: UUID(), pane: pane.uuid, dir: dir, agent: "claude", title: "fix", prompt: prompt)
    }

    /// 頼む側の接続。huid を通して hui に届ける
    private func requester(_ app: AppHarness) async throws -> (ServerClient, AnswerBox) {
        let client = try await ServerClient.connect(socketPath: app.serverPaths.socket.path, client: "test")
        let box = AnswerBox()
        client.onSpawnAnswer = { answer in MainActor.assumeIsolated { box.answers.append(answer) } }
        return (client, box)
    }

    @MainActor final class AnswerBox {
        var answers: [SpawnAnswer] = []
    }

    @Test func startOpensAWorkerWithoutMovingFocus() async throws {
        let app = try await AppHarness.make()
        defer { app.tearDown() }
        let origin = app.session.state.focusedPane.id
        try await app.waitUntil("shell") { app.foregroundPID(of: origin) != nil }
        app.windowController.workerApproval.start()
        _ = try await app.server.list()
        let (client, box) = try await requester(app)
        defer { client.close() }
        let asked = request(from: origin, prompt: "a\u{202E}b")
        #expect(try await client.spawn(asked).error == nil)
        try await app.waitUntil("panel") { app.windowController.workerApproval.panel != nil }
        let panel = try #require(app.windowController.workerApproval.panel)
        #expect(!panel.canBecomeKey && panel.isVisible)
        #expect(panel.promptView.string == "a<U+202E>b")
        #expect(!panel.startButton.isEnabled)
        try await app.waitUntil("armed") { panel.startButton.isEnabled }
        #expect(app.session.state.workspaces.count == 1)
        panel.startButton.performClick(nil)

        #expect(app.windowController.workerApproval.panel == nil)
        #expect(app.session.state.workspaces.count == 2)
        #expect(app.session.state.focusedPane.id == origin)
        let worker = try #require(app.session.state.workspaces.last)
        #expect(worker.customName == "fix")
        let pane = try #require(worker.tabs.first?.focusedPaneID)
        try await app.waitUntil("answered") { box.answers.map(\.outcome) == [.launched(pane.uuid)] }
        // sbxwrap が無い環境でも、失敗を読めるようペインが残る
        try await Task.sleep(for: .seconds(2))
        #expect(app.session.state.panes[pane] != nil)
    }

    @Test func denyAndWithdrawLeaveNothingBehind() async throws {
        let app = try await AppHarness.make()
        defer { app.tearDown() }
        let approval = app.windowController.workerApproval
        let origin = app.session.state.focusedPane.id
        approval.receive(request(from: origin))
        try #require(approval.panel).denyButton.performClick(nil)
        #expect(approval.panel == nil && app.session.state.workspaces.count == 1)

        let first = request(from: origin)
        let second = request(from: origin)
        approval.receive(first)
        approval.receive(second)
        #expect(approval.current == first)
        approval.withdraw(first.id)
        #expect(approval.current == second && approval.panel != nil)
        approval.withdraw(second.id)
        #expect(approval.current == nil && approval.panel == nil)
    }
}
