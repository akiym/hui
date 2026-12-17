import AppKit
import GhosttyKit
import Testing

@testable import hui

@MainActor
@Suite(.serialized, .timeLimit(.minutes(2))) struct SearchIntegrationTests {
    private func commandF(_ view: SurfaceView) {
        view.keyDown(with: KeyEvents.down("f", keyCode: KeyEvents.keyCodeF, flags: .command))
    }
    private func escapeDown(_ view: SurfaceView) {
        view.keyDown(with: KeyEvents.down("\u{1b}", keyCode: KeyEvents.keyCodeEscape))
    }
    private func escapeUp(_ view: SurfaceView) {
        view.keyUp(with: KeyEvents.up("\u{1b}", keyCode: KeyEvents.keyCodeEscape))
    }
    /// シェルに目印を出し、画面に出るまで待つ
    private func printMarker(_ app: AppHarness) async throws {
        app.sendText("printf 'needle-%s\\n' mark\n")
        try await app.waitUntil("marker") { (app.focusedView.readScreenText() ?? "").contains("needle-mark") }
    }

    @Test func commandFOpensSearch() async throws {
        let app = try await AppHarness.make()
        defer { app.tearDown() }
        try await app.waitUntil("prompt") { !(app.focusedView.readScreenText() ?? "").isEmpty }
        commandF(app.focusedView)
        let state = try #require(app.focusedView.searchState)
        #expect(state.needle == "")
        #expect(app.focusedView.searchBar != nil)
    }

    @Test func needleFindsScreenText() async throws {
        let app = try await AppHarness.make()
        defer { app.tearDown() }
        try await printMarker(app)
        commandF(app.focusedView)
        let state = try #require(app.focusedView.searchState)
        state.needle = "needle-mark"
        try await app.waitUntil("total") { (state.total ?? 0) >= 1 }
    }

    @Test func shortNeedleIsSearchedAfterDebounce() async throws {
        let app = try await AppHarness.make()
        defer { app.tearDown() }
        try await printMarker(app)
        commandF(app.focusedView)
        let state = try #require(app.focusedView.searchState)
        state.needle = "ne"
        try await app.waitUntil("total after debounce") { (state.total ?? 0) >= 1 }
    }

    @Test func startSearchWithNeedleReplacesExisting() async throws {
        let app = try await AppHarness.make()
        defer { app.tearDown() }
        try await printMarker(app)
        commandF(app.focusedView)
        let state = try #require(app.focusedView.searchState)
        state.needle = "zzz"
        let generation = state.focusGeneration
        app.focusedView.startSearch(needle: "needle-mark")  // search_selection 経由の START_SEARCH と同じ
        #expect(app.focusedView.searchState === state)
        #expect(state.needle == "needle-mark")
        #expect(state.focusGeneration == generation + 1)
        try await app.waitUntil("total") { (state.total ?? 0) >= 1 }
    }

    @Test func escapeWithEmptyNeedleClosesSearch() async throws {
        let app = try await AppHarness.make()
        defer { app.tearDown() }
        try await app.waitUntil("prompt") { !(app.focusedView.readScreenText() ?? "").isEmpty }
        commandF(app.focusedView)
        app.focusedView.searchBarDidPressEscape()
        #expect(app.focusedView.searchState == nil)
        #expect(app.focusedView.searchBar == nil)
        #expect(app.focusedView.window?.firstResponder === app.focusedView)
        #expect(app.focusedView.swallowsEscapeUp)
        escapeUp(app.focusedView)
        #expect(!app.focusedView.swallowsEscapeUp)
    }

    @Test func escapeWithNeedleKeepsSearchAndTerminalEscapeCloses() async throws {
        let app = try await AppHarness.make()
        defer { app.tearDown() }
        try await printMarker(app)
        commandF(app.focusedView)
        let state = try #require(app.focusedView.searchState)
        state.needle = "needle-mark"
        try await app.waitUntil("total") { (state.total ?? 0) >= 1 }
        app.focusedView.searchBarDidPressEscape()
        #expect(app.focusedView.searchState != nil)
        #expect(app.focusedView.window?.firstResponder === app.focusedView)
        escapeUp(app.focusedView)
        escapeDown(app.focusedView)  // libghostty の end_search バインド → END_SEARCH
        #expect(app.focusedView.searchState == nil)
    }

    @Test func escapeWithoutSearchIsHarmless() async throws {
        let app = try await AppHarness.make()
        defer { app.tearDown() }
        try await app.waitUntil("prompt") { !(app.focusedView.readScreenText() ?? "").isEmpty }
        escapeDown(app.focusedView)
        escapeUp(app.focusedView)
        #expect(app.focusedView.searchState == nil)
        #expect(!app.focusedView.swallowsEscapeUp)
    }

    @Test func otherKeyUpClearsEscapeSwallow() async throws {
        let app = try await AppHarness.make()
        defer { app.tearDown() }
        try await app.waitUntil("prompt") { !(app.focusedView.readScreenText() ?? "").isEmpty }
        commandF(app.focusedView)
        app.focusedView.searchBarDidPressEscape()
        app.focusedView.keyUp(with: KeyEvents.up("a", keyCode: KeyEvents.keyCodeA))
        #expect(!app.focusedView.swallowsEscapeUp)
    }

    @Test func searchFieldHoldsFirstResponder() async throws {
        let app = try await AppHarness.make()
        defer { app.tearDown() }
        try await app.waitUntil("prompt") { !(app.focusedView.readScreenText() ?? "").isEmpty }
        commandF(app.focusedView)
        let bar = try #require(app.focusedView.searchBar)
        #expect(bar.superview === app.paneArea)
        // SwiftUI の @FocusState は非同期に効く
        try await app.waitUntil("field focused") {
            ((app.focusedView.window?.firstResponder as? NSView)?.isDescendant(of: bar)) == true
        }
        #expect(!app.focusedView.focused)
    }

    @Test func searchBarIsPlacedAtTopRightOfPane() async throws {
        let app = try await AppHarness.make()
        defer { app.tearDown() }
        try await app.waitUntil("prompt") { !(app.focusedView.readScreenText() ?? "").isEmpty }
        commandF(app.focusedView)
        let bar = try #require(app.focusedView.searchBar)
        let pane = app.focusedView.frame
        #expect(abs(bar.frame.maxX - (pane.maxX - PaneAreaView.searchBarInset)) < 0.5)
        #expect(abs(bar.frame.minY - (pane.minY + PaneAreaView.searchBarInset)) < 0.5)  // PaneAreaView は flipped
        #expect(abs(bar.frame.width - bar.fittingSize.width) < 0.5)
        #expect(abs(bar.frame.height - bar.fittingSize.height) < 0.5)
    }

    @Test func windowFocusRoundTripKeepsSearchField() async throws {
        let app = try await AppHarness.make()
        defer { app.tearDown() }
        try await app.waitUntil("prompt") { !(app.focusedView.readScreenText() ?? "").isEmpty }
        commandF(app.focusedView)
        let bar = try #require(app.focusedView.searchBar)
        try await app.waitUntil("field focused") {
            ((app.focusedView.window?.firstResponder as? NSView)?.isDescendant(of: bar)) == true
        }
        app.session.setWindowFocused(false)
        app.session.setWindowFocused(true)
        #expect(((app.focusedView.window?.firstResponder as? NSView)?.isDescendant(of: bar)) == true)
        #expect(!app.focusedView.focused)
    }

    @Test func searchBarHidesWithItsTab() async throws {
        let app = try await AppHarness.make()
        defer { app.tearDown() }
        try await app.waitUntil("prompt") { !(app.focusedView.readScreenText() ?? "").isEmpty }
        let searching = app.focusedView
        commandF(searching)
        let state = try #require(searching.searchState)
        state.needle = "abc"
        let firstTab = app.session.state.activeTab.id
        app.session.perform(.newTab)
        let bar = try #require(searching.searchBar)
        #expect(bar.isHidden)
        app.session.selectTab(firstTab)
        #expect(!bar.isHidden)
        #expect(searching.searchState?.needle == "abc")
    }

    @Test func closingPaneWithSearchRemovesBar() async throws {
        let app = try await AppHarness.make()
        defer { app.tearDown() }
        try await app.waitUntil("prompt") { !(app.focusedView.readScreenText() ?? "").isEmpty }
        app.session.perform(.splitVertical)
        let closing = app.focusedView
        commandF(closing)
        let bar = try #require(closing.searchBar)
        app.session.closePane(closing.paneID)
        try await app.waitUntil("closed") { closing.surface == nil }
        #expect(bar.superview == nil)
        #expect(closing.searchState == nil)
    }

    @Test func focusingAnotherPanesSearchBarMovesPaneFocus() async throws {
        let app = try await AppHarness.make()
        defer { app.tearDown() }
        try await app.waitUntil("prompt") { !(app.focusedView.readScreenText() ?? "").isEmpty }
        let first = app.focusedView
        commandF(first)
        app.session.perform(.splitVertical)
        let second = app.focusedView
        #expect(second !== first)
        first.searchBarDidFocus()
        #expect(app.session.state.activeTab.focusedPaneID == first.paneID)
    }

    @Test func closingAnotherPanesSearchBarKeepsFocus() async throws {
        let app = try await AppHarness.make()
        defer { app.tearDown() }
        try await app.waitUntil("prompt") { !(app.focusedView.readScreenText() ?? "").isEmpty }
        let first = app.focusedView
        commandF(first)
        app.session.perform(.splitVertical)
        let second = app.focusedView
        #expect(second !== first)
        first.endSearch()  // 検索バーの × と同じ
        #expect(first.searchState == nil)
        #expect(app.session.state.activeTab.focusedPaneID == second.paneID)
        #expect(second.window?.firstResponder === second)
    }

    @Test func commandFAgainRefocusesSearchField() async throws {
        let app = try await AppHarness.make()
        defer { app.tearDown() }
        try await printMarker(app)
        commandF(app.focusedView)
        let state = try #require(app.focusedView.searchState)
        state.needle = "needle-mark"
        try await app.waitUntil("total") { (state.total ?? 0) >= 1 }
        app.focusedView.searchBarDidPressEscape()
        #expect(app.focusedView.window?.firstResponder === app.focusedView)
        escapeUp(app.focusedView)
        commandF(app.focusedView)
        let bar = try #require(app.focusedView.searchBar)
        try await app.waitUntil("field refocused") {
            ((app.focusedView.window?.firstResponder as? NSView)?.isDescendant(of: bar)) == true
        }
    }

    @Test func findMenuActionsOpenAndCloseSearch() async throws {
        let app = try await AppHarness.make()
        defer { app.tearDown() }
        try await app.waitUntil("prompt") { !(app.focusedView.readScreenText() ?? "").isEmpty }
        app.focusedView.find(nil)
        #expect(app.focusedView.searchState != nil)
        app.focusedView.findNext(nil)  // 検索語が無くても落ちない
        app.focusedView.findPrevious(nil)
        app.focusedView.selectionForFind(nil)  // 選択が無くても落ちない
        app.focusedView.findHide(nil)
        #expect(app.focusedView.searchState == nil)
    }

    @Test func searchBarForwardsFindActionsToItsSurface() async throws {
        let app = try await AppHarness.make()
        defer { app.tearDown() }
        try await app.waitUntil("prompt") { !(app.focusedView.readScreenText() ?? "").isEmpty }
        commandF(app.focusedView)
        let bar = try #require(app.focusedView.searchBar)
        #expect(
            (bar.supplementalTarget(forAction: #selector(SurfaceView.findNext(_:)), sender: nil) as AnyObject?)
                === app.focusedView)
        #expect(
            (bar.supplementalTarget(forAction: #selector(SurfaceView.findHide(_:)), sender: nil) as AnyObject?)
                === app.focusedView)
    }

    @Test func selectAllSelectsScreenText() async throws {
        let app = try await AppHarness.make()
        defer { app.tearDown() }
        try await printMarker(app)
        let surface = try #require(app.focusedView.surface)
        #expect(!ghostty_surface_has_selection(surface))
        app.focusedView.selectAll(nil)
        #expect(ghostty_surface_has_selection(surface))
    }

    @Test func editMenuHasFindItems() {
        let menu = AppDelegate.makeEditMenu()
        let items = Dictionary(uniqueKeysWithValues: menu.items.filter { !$0.isSeparatorItem }.map { ($0.title, $0) })
        #expect(
            items["Select All"]?.keyEquivalent == "a" && items["Select All"]?.keyEquivalentModifierMask == [.command])
        #expect(
            items["Find\u{2026}"]?.keyEquivalent == "f"
                && items["Find\u{2026}"]?.keyEquivalentModifierMask == [.command])
        #expect(items["Find Next"]?.keyEquivalent == "g" && items["Find Next"]?.keyEquivalentModifierMask == [.command])
        #expect(
            items["Find Previous"]?.keyEquivalent == "g"
                && items["Find Previous"]?.keyEquivalentModifierMask == [.command, .shift])
        #expect(items["Use Selection for Find"]?.keyEquivalent == "")
        #expect(
            items["Hide Find Bar"]?.keyEquivalent == "f"
                && items["Hide Find Bar"]?.keyEquivalentModifierMask == [.command, .shift])
    }
}
