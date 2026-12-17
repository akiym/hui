import AppKit
import HuiCore
import Testing

@testable import hui

@MainActor
@Suite(.serialized, .timeLimit(.minutes(2))) struct CommandPaletteModelTests {
    @Test func queryFiltersAndResetsSelection() async throws {
        var state = SessionState(initialCwd: NSHomeDirectory())
        state.renameWorkspace(state.activeWorkspaceID, name: "alpha")
        _ = state.newWorkspace(cwd: NSHomeDirectory())
        state.renameWorkspace(state.activeWorkspaceID, name: "beta")
        let app = try await AppHarness.make(state: state)
        defer { app.tearDown() }
        let model = CommandPaletteModel()
        // 今いる beta が Recent で先頭、残りが Spaces
        #expect(model.items(in: app.session).map(\.title) == ["beta", "alpha"])
        #expect(model.sections(in: app.session).map(\.title) == ["Recent", "Spaces"])
        model.move(by: 1, in: app.session)
        #expect(model.selected(in: app.session)?.title == "alpha")
        model.query = "al"
        #expect(model.items(in: app.session).map(\.title) == ["alpha"])
        #expect(model.selectedTarget == nil)
        #expect(model.selected(in: app.session)?.title == "alpha")
        model.query = "zzz"
        #expect(model.selected(in: app.session) == nil)
        model.move(by: 1, in: app.session)
        #expect(model.selectedTarget == nil)
        #expect(model.selected(in: app.session) == nil)
    }

    @Test func selectionIsClampedWhenItemsShrink() async throws {
        var state = SessionState(initialCwd: NSHomeDirectory())
        let second = state.newWorkspace(cwd: NSHomeDirectory())
        let app = try await AppHarness.make(state: state)
        defer { app.tearDown() }
        let model = CommandPaletteModel()
        model.move(by: 1, in: app.session)
        #expect(model.selectedIndex(in: app.session) == 1)
        app.session.closePane(second)
        #expect(model.selected(in: app.session)?.target == .space(app.session.state.workspaces[0].id))
        #expect(model.selectedIndex(in: app.session) == 0)
    }

    @Test func selectionFollowsTargetWhenItemsReorder() async throws {
        var state = SessionState(initialCwd: NSHomeDirectory())
        state.renameWorkspace(state.activeWorkspaceID, name: "alpha")
        _ = state.newWorkspace(cwd: NSHomeDirectory())
        state.renameWorkspace(state.activeWorkspaceID, name: "beta")
        _ = state.newWorkspace(cwd: NSHomeDirectory())
        state.renameWorkspace(state.activeWorkspaceID, name: "gamma")
        let beta = state.workspaces[1].id
        let app = try await AppHarness.make(state: state)
        defer { app.tearDown() }
        let model = CommandPaletteModel()
        // 今いる gamma が Recent、残りは木の順
        #expect(model.items(in: app.session).map(\.title) == ["gamma", "alpha", "beta"])
        model.move(by: 2, in: app.session)
        #expect(model.selected(in: app.session)?.title == "beta")
        app.session.moveNode(.space(beta), to: nil, at: 0)
        #expect(model.items(in: app.session).map(\.title) == ["gamma", "beta", "alpha"])
        #expect(model.selected(in: app.session)?.title == "beta")
        #expect(model.selectedIndex(in: app.session) == 1)
    }

    @Test func agentsThatChangedStateComeAboveRecentAndAreSelected() async throws {
        var state = SessionState(initialCwd: NSHomeDirectory())
        state.renameWorkspace(state.activeWorkspaceID, name: "alpha")
        let alpha = state.activeWorkspaceID
        let betaPane = state.newWorkspace(cwd: NSHomeDirectory())
        state.renameWorkspace(state.activeWorkspaceID, name: "beta")
        let beta = state.activeWorkspaceID
        let app = try await AppHarness.make(state: state)
        defer { app.tearDown() }
        app.session.selectWorkspace(alpha)
        let model = CommandPaletteModel()
        #expect(model.selected(in: app.session)?.title == "beta")
        // beta の agent が done になると Recent の上に出て、⌘E → Return で飛べる
        app.session.updateAgent(betaPane, AgentInfo(kind: .claude, state: .done))
        #expect(model.sections(in: app.session).map(\.title) == ["Done", "Recent"])
        let ref = AgentRef(workspaceID: beta, tabID: app.session.state.tab(containing: betaPane)!.id, paneID: betaPane)
        #expect(model.selected(in: app.session)?.target == .agent(ref))
        #expect(model.items(in: app.session).map(\.target) == [.agent(ref), .space(alpha), .space(beta)])
    }

    @Test func defaultSelectionIsThePlaceVisitedBeforeTheCurrentOne() async throws {
        var state = SessionState(initialCwd: NSHomeDirectory())
        state.renameWorkspace(state.activeWorkspaceID, name: "alpha")
        let alpha = state.activeWorkspaceID
        _ = state.newWorkspace(cwd: NSHomeDirectory())
        state.renameWorkspace(state.activeWorkspaceID, name: "beta")
        let beta = state.activeWorkspaceID
        let app = try await AppHarness.make(state: state)
        defer { app.tearDown() }
        app.session.selectWorkspace(alpha)
        app.session.selectWorkspace(beta)
        app.session.selectWorkspace(alpha)
        #expect(app.session.recentTargets.targets == [.space(alpha), .space(beta)])
        let model = CommandPaletteModel()
        #expect(model.items(in: app.session).map(\.title) == ["alpha", "beta"])
        #expect(model.selectedTarget == nil)
        #expect(model.selected(in: app.session)?.title == "beta")
        model.query = "al"
        #expect(model.selected(in: app.session)?.title == "alpha")
    }
}
