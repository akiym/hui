import AppKit
import HuiCore
import Testing

@testable import hui

@MainActor
@Suite(.serialized, .timeLimit(.minutes(2))) struct CommandPaletteTests {
    private func twoSpaces() -> SessionState {
        var state = SessionState(initialCwd: NSHomeDirectory())
        state.renameWorkspace(state.activeWorkspaceID, name: "alpha")
        _ = state.newWorkspace(cwd: NSHomeDirectory())
        state.renameWorkspace(state.activeWorkspaceID, name: "beta")
        state.selectWorkspace(state.workspaces[0].id)
        return state
    }

    @Test func performOpensPanelAsChildWindow() async throws {
        let app = try await AppHarness.make(state: twoSpaces())
        defer { app.tearDown() }
        let controller = app.windowController.commandPalette
        app.session.perform(.commandPalette)
        #expect(controller.isOpen)
        let panel = try #require(controller.panel)
        #expect(panel.isVisible)
        #expect(app.windowController.window?.childWindows?.contains(panel) == true)
        #expect(controller.model?.query == "")
        #expect(panel.frame.width == 520)
    }

    @Test func commandEThroughRouterOpensPalette() async throws {
        let app = try await AppHarness.make(state: twoSpaces())
        defer { app.tearDown() }
        #expect(app.press(KeyEvents.down("e", keyCode: 14, flags: .command)))
        #expect(app.windowController.commandPalette.isOpen)
    }

    @Test func commandShiftEThroughRouterOpensAgentPalette() async throws {
        let app = try await AppHarness.make(state: twoSpaces())
        defer { app.tearDown() }
        #expect(app.press(KeyEvents.down("E", keyCode: 14, flags: [.command, .shift])))
        let controller = app.windowController.commandPalette
        #expect(controller.isOpen)
        #expect(controller.model?.scope == .agents)
    }

    @Test func agentPaletteListsOnlyAgents() async throws {
        var state = twoSpaces()
        let target = state.workspaces[1].tabs[0].focusedPaneID
        state.setAgent(target, AgentInfo(kind: .claude, state: .working))
        let app = try await AppHarness.make(state: state)
        defer { app.tearDown() }
        let controller = app.windowController.commandPalette
        app.session.perform(.agentPalette)
        let model = try #require(controller.model)
        let ref = AgentRef(
            workspaceID: app.session.state.workspaces[1].id, tabID: app.session.state.workspaces[1].tabs[0].id,
            paneID: target)
        #expect(model.items(in: app.session).map(\.target) == [.agent(ref)])
        controller.activateSelection()
        #expect(app.session.state.focusedPane.id == target)
    }

    @Test func reopeningAsCommandPaletteShowsSpacesAgain() async throws {
        let app = try await AppHarness.make(state: twoSpaces())
        defer { app.tearDown() }
        let controller = app.windowController.commandPalette
        app.session.perform(.agentPalette)
        #expect(try #require(controller.model).items(in: app.session).isEmpty)
        controller.close(reason: .escape)
        app.session.perform(.commandPalette)
        #expect(try #require(controller.model).scope == .all)
        #expect(try #require(controller.model).items(in: app.session).count == 2)
    }

    @Test func commandEKeyDownLeavesNoStaleSwallow() async throws {
        let app = try await AppHarness.make(state: twoSpaces())
        defer { app.tearDown() }
        let view = app.focusedView
        let window = try #require(app.windowController.window)
        window.makeFirstResponder(view)
        view.keyDown(with: KeyEvents.down("e", keyCode: 14, flags: .command))
        #expect(app.windowController.commandPalette.isOpen)
        #expect(view.swallowedKeyCodes.isEmpty)
        #expect(window.firstResponder !== view)
    }

    @Test func reopeningUsesFreshModelAndFocusesField() async throws {
        let app = try await AppHarness.make(state: twoSpaces())
        defer { app.tearDown() }
        let controller = app.windowController.commandPalette
        app.session.perform(.commandPalette)
        let first = try #require(controller.model)
        first.query = "beta"
        controller.close(reason: .escape)
        app.session.perform(.commandPalette)
        #expect(controller.isOpen)
        let second = try #require(controller.model)
        #expect(second !== first)
        #expect(second.query == "")
        try await app.waitUntil("field focused") { controller.panel?.firstResponder is NSTextView }
    }

    @Test func activatingSpaceSwitchesAndCloses() async throws {
        let app = try await AppHarness.make(state: twoSpaces())
        defer { app.tearDown() }
        let controller = app.windowController.commandPalette
        app.session.perform(.commandPalette)
        let model = try #require(controller.model)
        model.query = "beta"
        controller.activateSelection()
        #expect(!controller.isOpen)
        #expect(app.session.name(of: app.session.state.activeWorkspace) == "beta")
        #expect(app.windowController.window?.firstResponder === app.focusedView)
    }

    @Test func enterRightAfterOpeningGoesToThePreviousPlace() async throws {
        let app = try await AppHarness.make(state: twoSpaces())
        defer { app.tearDown() }
        let beta = app.session.state.workspaces[1].id
        let alpha = app.session.state.workspaces[0].id
        app.session.selectWorkspace(beta)
        app.session.selectWorkspace(alpha)
        let controller = app.windowController.commandPalette
        app.session.perform(.commandPalette)
        #expect(controller.model?.selected(in: app.session)?.target == .space(beta))
        controller.activateSelection()
        #expect(app.session.state.activeWorkspaceID == beta)
        // 戻った先が先頭、さっきまでいた alpha がその次
        #expect(app.session.recentTargets.targets.prefix(2) == [.space(beta), .space(alpha)])
    }

    @Test func activatingAgentFocusesItsPane() async throws {
        var state = twoSpaces()
        let target = state.workspaces[1].tabs[0].focusedPaneID
        state.setAgent(target, AgentInfo(kind: .claude, state: .working))
        state.updatePane(target) { $0.title = "✳ Fix palette" }
        let app = try await AppHarness.make(state: state)
        defer { app.tearDown() }
        let controller = app.windowController.commandPalette
        app.session.perform(.commandPalette)
        controller.model?.query = "fix pal"
        controller.activateSelection()
        #expect(app.session.state.focusedPane.id == target)
        #expect(app.session.state.activeWorkspaceID == app.session.state.workspaces[1].id)
    }

    @Test func activatingWithNoMatchKeepsPaletteOpen() async throws {
        let app = try await AppHarness.make(state: twoSpaces())
        defer { app.tearDown() }
        let controller = app.windowController.commandPalette
        app.session.perform(.commandPalette)
        controller.model?.query = "zzz"
        controller.activateSelection()
        #expect(controller.isOpen)
    }

    // 飲み込むキーは NSApp.currentEvent から取るので、ここでは偽装できず確かめない
    @Test func escapeClosesAndRestoresTerminalFocus() async throws {
        let app = try await AppHarness.make(state: twoSpaces())
        defer { app.tearDown() }
        let controller = app.windowController.commandPalette
        app.session.perform(.commandPalette)
        controller.close(reason: .escape)
        #expect(!controller.isOpen)
        #expect(controller.panel?.isVisible == false)
        #expect(app.windowController.window?.firstResponder === app.focusedView)
    }

    @Test func resignedKeyClosesWithoutSwallowing() async throws {
        let app = try await AppHarness.make(state: twoSpaces())
        defer { app.tearDown() }
        let controller = app.windowController.commandPalette
        app.session.perform(.commandPalette)
        controller.close(reason: .resignedKey)
        #expect(!controller.isOpen)
        #expect(!app.focusedView.swallowsEscapeUp)
        #expect(app.focusedView.swallowedKeyCodes.isEmpty)
        #expect(app.windowController.window?.firstResponder === app.focusedView)
    }

    @Test func panelHeightFollowsItems() async throws {
        let app = try await AppHarness.make(state: twoSpaces())
        defer { app.tearDown() }
        let controller = app.windowController.commandPalette
        app.session.perform(.commandPalette)
        let panel = try #require(controller.panel)
        try await app.waitUntil("panel fits two spaces") { panel.frame.height > 44 }
        let full = panel.frame.height
        controller.model?.query = "zzz"
        try await app.waitUntil("panel shrinks to no matches") { panel.frame.height < full }
    }

    @Test func relayoutKeepsPanelCenteredAfterResize() async throws {
        let app = try await AppHarness.make(state: twoSpaces())
        defer { app.tearDown() }
        let window = try #require(app.windowController.window)
        let controller = app.windowController.commandPalette
        app.session.perform(.commandPalette)
        var frame = window.frame
        frame.size.width += 200
        window.setFrame(frame, display: true)
        let panel = try #require(controller.panel)
        #expect(abs(panel.frame.midX - window.frame.midX) < 1)
        #expect(abs(panel.frame.maxY - (window.contentLayoutRect.maxY + window.frame.minY - 48)) < 1)
    }
}
