import Testing

@testable import HuiCore

@Test func keyTableMapsViKeys() {
    #expect(CopyMode.command(for: press("h")) == .left)
    #expect(CopyMode.command(for: press("l")) == .right)
    #expect(CopyMode.command(for: press("k")) == .up)
    #expect(CopyMode.command(for: press("j")) == .down)
    #expect(CopyMode.command(for: press("", named: .left)) == .left)
    #expect(CopyMode.command(for: press("", named: .down)) == .down)
    #expect(CopyMode.command(for: press("0")) == .lineStart)
    #expect(CopyMode.command(for: press("/", named: .slash)) == .searchForward)
    #expect(CopyMode.command(for: press("?", [.shift])) == .searchBackward)
    #expect(CopyMode.command(for: press("n")) == .searchNext)
    #expect(CopyMode.command(for: press("N", [.shift])) == .searchPrevious)
    #expect(CopyMode.command(for: press("$", [.shift])) == .lineEnd)
    #expect(
        CopyMode.command(
            for: KeyPress(
                modifiers: [.ctrl], characters: "\u{15}", charactersIgnoringModifiers: "u", namedKey: nil,
                isModifierOnly: false)) == .halfPageUp)
    #expect(
        CopyMode.command(
            for: KeyPress(
                modifiers: [.ctrl], characters: "\u{04}", charactersIgnoringModifiers: "d", namedKey: nil,
                isModifierOnly: false)) == .halfPageDown)
    #expect(
        CopyMode.command(
            for: KeyPress(
                modifiers: [.ctrl], characters: "\u{02}", charactersIgnoringModifiers: "b", namedKey: nil,
                isModifierOnly: false)) == .pageUp)
    #expect(
        CopyMode.command(
            for: KeyPress(
                modifiers: [.ctrl], characters: "\u{06}", charactersIgnoringModifiers: "f", namedKey: nil,
                isModifierOnly: false)) == .pageDown)
    #expect(CopyMode.command(for: press("g")) == .top)
    #expect(CopyMode.command(for: press("G", [.shift])) == .bottom)
    #expect(CopyMode.command(for: press(" ", named: .space)) == .beginSelection)
    #expect(CopyMode.command(for: press("v")) == .beginSelection)
    #expect(CopyMode.command(for: press("\r", named: .enter)) == .copyAndExit)
    #expect(CopyMode.command(for: press("q")) == .cancel)
    #expect(CopyMode.command(for: press("\u{1b}", named: .escape)) == .cancel)
    #expect(CopyMode.command(for: press("w")) == nil)
}

@Test func copyModeResolvesTableAndIgnoresTheRest() {
    var state = KeyRouterState()
    let km = Keymap.default
    #expect(!state.copyModeActive)
    state.enterCopyMode()
    #expect(state.copyModeActive)
    #expect(state.resolve(press("j"), keymap: km) == .copy(.down))
    #expect(state.resolve(press("w"), keymap: km) == .ignore)
    let ctrlB = KeyPress(
        modifiers: [.ctrl], characters: "\u{02}", charactersIgnoringModifiers: "b", namedKey: nil,
        isModifierOnly: false)
    #expect(state.resolve(ctrlB, keymap: km) == .copy(.pageUp))
    #expect(state.resolve(prefixKey, keymap: km) == .ignore)  // prefix キーより copy mode の表が先
    #expect(state.resolve(press("f", [.cmd]), keymap: km) == .forward)
    #expect(state.resolve(shiftOnly, keymap: km) == .ignore)
    #expect(state.copyModeActive)
    #expect(!state.prefixActive)
}

@Test func enterAndCancelLeaveCopyMode() {
    var state = KeyRouterState()
    let km = Keymap.default
    state.enterCopyMode()
    #expect(state.resolve(press("\r", named: .enter), keymap: km) == .copy(.copyAndExit))
    #expect(!state.copyModeActive)
    state.enterCopyMode()
    #expect(state.resolve(press("q"), keymap: km) == .copy(.cancel))
    #expect(!state.copyModeActive)
    state.enterCopyMode()
    state.exitCopyMode()
    #expect(!state.copyModeActive)
    #expect(state.resolve(press("j"), keymap: km) == .forward)
}

@Test func prefixBracketIsCopyModeAction() throws {
    var state = KeyRouterState()
    let km = Keymap.default
    _ = state.resolve(prefixKey, keymap: km)
    #expect(state.resolve(press("[", named: .bracketleft), keymap: km) == .action(.copyMode))
    #expect(!state.copyModeActive)  // 入るのは Session が surface を用意してから
}
