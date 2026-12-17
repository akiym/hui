import AppKit
import HuiCore
import Testing

@testable import hui

/// escaping な closure から var を捕まえられないので、呼ばれた記録は参照型に溜める
@MainActor private final class CloseSpaceRecorder {
    var asked: [CloseSpacePrompt] = []
    var pending: CheckedContinuation<CloseSpaceChoice, Never>?
    var activeWhenAsked: WorkspaceID?

    func install(on session: Session, answer: CloseSpaceChoice) {
        session.askCloseSpace = { [self, weak session] prompt in
            asked.append(prompt)
            activeWhenAsked = session?.state.activeWorkspaceID
            return CloseSpaceAnswer(choice: answer)
        }
    }

    func installPending(on session: Session) {
        session.askCloseSpace = { [self, weak session] prompt in
            asked.append(prompt)
            activeWhenAsked = session?.state.activeWorkspaceID
            let choice: CloseSpaceChoice = await withCheckedContinuation { pending = $0 }
            return CloseSpaceAnswer(choice: choice)
        }
    }

    func answer(_ choice: CloseSpaceChoice) {
        pending?.resume(returning: choice)
        pending = nil
    }
}

@MainActor @Suite(.serialized, .timeLimit(.minutes(2)))
struct CloseSpaceConfirmTests {
    @MainActor private struct Fixture {
        let app: AppHarness
        let first: PaneID
        let second: PaneID
        let ws: WorkspaceID
        let workspace: Workspace
        let order: [WorkspaceID]
        let recorder = CloseSpaceRecorder()
    }

    /// 2 つ目の space(active)に pane が 1 つだけある状態
    private func makeFixture() async throws -> Fixture {
        var state = SessionState(initialCwd: NSHomeDirectory())
        let first = state.focusedPane.id
        let second = state.newWorkspace(cwd: NSTemporaryDirectory())
        let app = try await AppHarness.make(state: state)
        return Fixture(
            app: app, first: first, second: second, ws: state.activeWorkspaceID, workspace: state.activeWorkspace,
            order: state.workspaces.map(\.id))
    }

    @Test func lastPaneAsksAndKeepReopensOnePaneInTheSameSpace() async throws {
        let f = try await makeFixture()
        let app = f.app
        defer { app.tearDown() }
        f.recorder.install(on: app.session, answer: .keep)
        app.session.closePane(f.second)
        try await app.waitUntil("reopened") { app.session.state.panes[f.second] == nil }
        #expect(f.recorder.asked.count == 1)
        #expect(f.recorder.asked[0].message == "Close the space \"\(app.session.name(of: f.workspace))\"?")
        #expect(app.session.state.workspaces.map(\.id) == f.order)
        #expect(app.session.state.activeWorkspaceID == f.ws)
        #expect(app.session.state.activeWorkspace.tabs.count == 1)
        #expect(app.session.state.focusedPane.cwd == f.workspace.cwd)
        #expect(app.session.surfaceView(for: app.session.state.focusedPane.id) != nil)
    }

    @Test func lastPaneAsksAndCloseRemovesTheSpace() async throws {
        let f = try await makeFixture()
        let app = f.app
        defer { app.tearDown() }
        f.recorder.install(on: app.session, answer: .close)
        app.session.closePane(f.second)
        try await app.waitUntil("closed") { app.session.state.workspaces.count == 1 }
        #expect(f.recorder.asked.count == 1)
        #expect(app.session.state.panes[f.second] == nil)
    }

    @Test func closeTabActionAsksForTheLastTab() async throws {
        let f = try await makeFixture()
        let app = f.app
        defer { app.tearDown() }
        f.recorder.install(on: app.session, answer: .keep)
        app.session.perform(.closeTab)
        try await app.waitUntil("reopened") { app.session.state.panes[f.second] == nil }
        #expect(f.recorder.asked.count == 1)
        #expect(app.session.state.workspaces.count == 2)
    }

    @Test func nonLastPaneClosesWithoutAsking() async throws {
        let f = try await makeFixture()
        let app = f.app
        defer { app.tearDown() }
        f.recorder.install(on: app.session, answer: .close)
        app.session.perform(.splitVertical)
        let split = app.session.state.activeTab.focusedPaneID
        app.session.closePane(split)
        #expect(app.session.state.panes[split] == nil)
        #expect(f.recorder.asked.isEmpty)
    }

    @Test func onlySpaceReopensWithoutAsking() async throws {
        let app = try await AppHarness.make()
        defer { app.tearDown() }
        let recorder = CloseSpaceRecorder()
        recorder.install(on: app.session, answer: .close)
        let only = app.session.state.focusedPane.id
        app.session.closePane(only)
        #expect(app.session.state.panes[only] == nil)
        #expect(app.session.state.workspaces.count == 1)
        #expect(app.session.state.activeWorkspace.tabs.count == 1)
        #expect(recorder.asked.isEmpty)
    }

    @Test func closeWorkspaceActionDoesNotAsk() async throws {
        let f = try await makeFixture()
        let app = f.app
        defer { app.tearDown() }
        f.recorder.install(on: app.session, answer: .close)
        app.session.perform(.closeWorkspace)
        #expect(app.session.state.workspaces.count == 1)
        #expect(f.recorder.asked.isEmpty)
    }

    @Test func backgroundSpaceIsSelectedBeforeAsking() async throws {
        let f = try await makeFixture()
        let app = f.app
        defer { app.tearDown() }
        f.recorder.install(on: app.session, answer: .keep)
        app.session.selectWorkspace(f.order[0])
        #expect(app.session.state.activeWorkspaceID != f.ws)
        app.session.closePane(f.second)
        try await app.waitUntil("reopened") { app.session.state.panes[f.second] == nil }
        #expect(f.recorder.activeWhenAsked == f.ws)
        #expect(app.session.state.activeWorkspaceID == f.ws)
    }

    @Test func closeOnBackgroundSpaceReturnsToPreviousSpace() async throws {
        var state = SessionState(initialCwd: NSHomeDirectory())
        let origin = state.activeWorkspaceID
        let second = state.newWorkspace(cwd: NSTemporaryDirectory())
        let secondWS = state.activeWorkspaceID
        // 閉じた space の隣に別の space を置き、戻さなければ隣が active になるようにする
        _ = state.newWorkspace(cwd: NSTemporaryDirectory())
        state.selectWorkspace(origin)
        let app = try await AppHarness.make(state: state)
        defer { app.tearDown() }
        let recorder = CloseSpaceRecorder()
        recorder.install(on: app.session, answer: .close)
        app.session.closePane(second)
        try await app.waitUntil("closed") { app.session.state.workspaces.count == 2 }
        #expect(recorder.activeWhenAsked == secondWS)
        #expect(app.session.state.activeWorkspaceID == origin)
    }

    @Test func answerAfterSpaceAlreadyClosedDoesNothing() async throws {
        let f = try await makeFixture()
        let app = f.app
        defer { app.tearDown() }
        f.recorder.installPending(on: app.session)
        app.session.closePane(f.second)
        try await app.waitUntil("asked") { f.recorder.pending != nil }
        app.session.perform(.closeWorkspace)
        // ペインの題や pwd の更新は待つ間にも届きうるので、状態全体ではなく space とペインの顔ぶれを比べる
        let workspaces = app.session.state.workspaces.map(\.id)
        let panes = Set(app.session.state.panes.keys)
        f.recorder.answer(.keep)
        try await Task.sleep(for: .milliseconds(100))
        #expect(app.session.state.workspaces.map(\.id) == workspaces)
        #expect(Set(app.session.state.panes.keys) == panes)
        #expect(app.session.state.workspaces.count == 1)
    }

    @Test func answerAfterAnotherPaneAppearedClosesPlainly() async throws {
        let f = try await makeFixture()
        let app = f.app
        defer { app.tearDown() }
        f.recorder.installPending(on: app.session)
        app.session.closePane(f.second)
        try await app.waitUntil("asked") { f.recorder.pending != nil }
        app.session.perform(.splitVertical)
        let split = app.session.state.activeTab.focusedPaneID
        f.recorder.answer(.close)
        try await app.waitUntil("closed plainly") { app.session.state.panes[f.second] == nil }
        #expect(app.session.state.workspaces.count == 2)
        #expect(app.session.state.activeTab.tree == .leaf(split))
    }

    @Test func secondRequestForTheSamePaneIsDroppedAfterAnswer() async throws {
        let f = try await makeFixture()
        let app = f.app
        defer { app.tearDown() }
        f.recorder.installPending(on: app.session)
        app.session.closePane(f.second)
        try await app.waitUntil("asked") { f.recorder.pending != nil }
        app.session.closePane(f.second)
        f.recorder.answer(.keep)
        try await app.waitUntil("reopened") { app.session.state.panes[f.second] == nil }
        try await Task.sleep(for: .milliseconds(100))
        #expect(f.recorder.asked.count == 1)
        #expect(app.session.state.workspaces.count == 2)
        #expect(app.session.state.activeWorkspace.tabs.count == 1)
    }
}
