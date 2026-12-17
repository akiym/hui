import Testing

@testable import HuiCore

@Test func defaultKeymapHasHerdrBindings() throws {
    #expect(Keymap.default.prefix == (try KeyChord.parse("ctrl+t")))
    #expect(Keymap.default.bindings[.prefixed(try KeyChord.parse("c"))] == .newTab)
    #expect(Keymap.default.bindings[.prefixed(try KeyChord.parse("%"))] == .splitVertical)
    #expect(Keymap.default.bindings[.prefixed(try KeyChord.parse("\""))] == .splitHorizontal)
    #expect(Keymap.default.bindings[.prefixed(try KeyChord.parse("comma"))] == .renameTab)
    #expect(Keymap.default.bindings[.prefixed(try KeyChord.parse("shift+j"))] == .nextAgent)
    #expect(Keymap.default.bindings[.prefixed(try KeyChord.parse("shift+k"))] == .previousAgent)
    #expect(Keymap.default.bindings[.prefixed(try KeyChord.parse("3"))] == .switchTab(3))
    #expect(Keymap.default.bindings[.prefixed(try KeyChord.parse("{"))] == .swapPanePrevious)
    #expect(Keymap.default.bindings[.prefixed(try KeyChord.parse("}"))] == .swapPaneNext)
    #expect(Action.parse(name: "swap_pane_next") == .swapPaneNext)
    #expect(Action.parse(name: "swap_pane_previous") == .swapPanePrevious)
    #expect(Keymap.default.bindings[.prefixed(try KeyChord.parse("shift+x"))] == .closeTab)
    #expect(Keymap.default.bindings[.prefixed(try KeyChord.parse("["))] == .copyMode)
    #expect(Action.parse(name: "copy_mode") == .copyMode)
}

@Test func prefixThenKeyRunsActionAndLeavesPrefixMode() {
    var state = KeyRouterState()
    let km = Keymap.default
    #expect(state.resolve(prefixKey, keymap: km) == .enterPrefix)
    #expect(state.prefixActive)
    #expect(state.resolve(press("c"), keymap: km) == .action(.newTab))
    #expect(!state.prefixActive)
    #expect(state.resolve(press("c"), keymap: km) == .forward)
}

@Test func prefixTwiceSendsPrefix() {
    var state = KeyRouterState()
    let km = Keymap.default
    _ = state.resolve(prefixKey, keymap: km)
    #expect(state.resolve(prefixKey, keymap: km) == .sendPrefix)
    #expect(!state.prefixActive)
}

@Test func unboundKeyInPrefixModeIsIgnoredAndExits() {
    var state = KeyRouterState()
    let km = Keymap.default
    _ = state.resolve(prefixKey, keymap: km)
    #expect(state.resolve(press("q"), keymap: km) == .ignore)
    #expect(!state.prefixActive)
    #expect(state.resolve(press("c"), keymap: km) == .forward)
}

@Test func cancelPrefixMakesNextKeyForward() {
    var state = KeyRouterState()
    let km = Keymap.default
    _ = state.resolve(prefixKey, keymap: km)
    state.cancelPrefix()
    #expect(!state.prefixActive)
    #expect(state.resolve(press("c"), keymap: km) == .forward)
}

@Test func modifierOnlyPressKeepsPrefixMode() {
    var state = KeyRouterState()
    let km = Keymap.default
    _ = state.resolve(prefixKey, keymap: km)
    #expect(state.resolve(shiftOnly, keymap: km) == .ignore)
    #expect(state.prefixActive)
    #expect(state.resolve(press("X", [.shift]), keymap: km) == .action(.closeTab))
}

@Test func shiftPlusLetterResolvesInPrefixMode() {
    var state = KeyRouterState()
    let km = Keymap.default
    _ = state.resolve(prefixKey, keymap: km)
    #expect(state.resolve(press("J", [.shift]), keymap: km) == .action(.nextAgent))
    _ = state.resolve(prefixKey, keymap: km)
    #expect(state.resolve(press("H", [.shift]), keymap: km) == .ignore)
}

@Test func directBindingWorksWithoutPrefix() throws {
    var km = Keymap.default
    km.bindings[.direct(try KeyChord.parse("ctrl+alt+h"))] = .focusPaneLeft
    var state = KeyRouterState()
    let p = KeyPress(
        modifiers: [.ctrl, .alt], characters: "\u{08}", charactersIgnoringModifiers: "h", namedKey: nil,
        isModifierOnly: false)
    #expect(state.resolve(p, keymap: km) == .action(.focusPaneLeft))
    #expect(!state.prefixActive)
}

@Test func bindingParse() throws {
    #expect(try Binding.parse(" Prefix+C ") == .prefixed(try KeyChord.parse("c")))
    #expect(try Binding.parse("ctrl+alt+h") == .direct(try KeyChord.parse("ctrl+alt+h")))
    #expect(throws: KeyChordError.missingKey) { try Binding.parse("prefix+") }
}

@Test func actionNamesParse() {
    #expect(Action.parse(name: "focus_pane_left") == .focusPaneLeft)
    #expect(Action.parse(name: "switch_tab") == .switchTab(0))
    #expect(Action.parse(name: "command") == nil)
    #expect(Action.parse(name: "fly") == nil)
}

@Test func notifyWhenDoneIsPrefixW() throws {
    #expect(Keymap.default.bindings[.prefixed(try KeyChord.parse("w"))] == .notifyWhenDone)
    #expect(Action.parse(name: "notify_when_done") == .notifyWhenDone)
}

@Test func commandPaletteIsBoundToCommandEByDefault() throws {
    #expect(Keymap.default.bindings[.direct(try KeyChord.parse("cmd+e"))] == .commandPalette)
    #expect(Action.parse(name: "command_palette") == .commandPalette)
}

@Test func commandERunsPaletteWithoutPrefix() {
    var state = KeyRouterState()
    #expect(state.resolve(press("e", [.cmd]), keymap: .default) == .action(.commandPalette))
    #expect(!state.prefixActive)
}

@Test func agentPaletteIsBoundToCommandShiftEByDefault() throws {
    #expect(Keymap.default.bindings[.direct(try KeyChord.parse("cmd+shift+e"))] == .agentPalette)
    #expect(Action.parse(name: "agent_palette") == .agentPalette)
}

@Test func commandShiftERunsAgentPaletteWithoutPrefix() {
    var state = KeyRouterState()
    #expect(state.resolve(press("E", [.cmd, .shift]), keymap: .default) == .action(.agentPalette))
    #expect(state.resolve(press("e", [.cmd]), keymap: .default) == .action(.commandPalette))
    #expect(!state.prefixActive)
}
