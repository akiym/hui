import AppKit
import HuiCore
import Testing

@testable import hui

@MainActor
@Suite struct KeyRouterTests {
    @Test func controlLetterKeepsRawAndUnshiftedCharacters() {
        let press = KeyRouter.keyPress(
            from: KeyEvents.down("\u{02}", ignoringModifiers: "b", keyCode: KeyEvents.keyCodeB, flags: .control))
        #expect(press.modifiers == [.ctrl])
        #expect(press.characters == "\u{02}")
        #expect(press.charactersIgnoringModifiers == "b")
        #expect(press.unshiftedCharacters == "b")
        #expect(press.namedKey == nil)
        #expect(!press.isModifierOnly)
    }

    @Test func allModifiersAreMapped() {
        let press = KeyRouter.keyPress(
            from: KeyEvents.down("a", keyCode: KeyEvents.keyCodeA, flags: [.control, .option, .shift, .command]))
        #expect(press.modifiers == [.ctrl, .alt, .shift, .cmd])
    }

    @Test func spaceIsNamedByKeyCode() {
        let press = KeyRouter.keyPress(from: KeyEvents.down(" ", keyCode: KeyEvents.keyCodeSpace))
        #expect(press.namedKey == .space)
    }

    @Test func flagsChangedIsModifierOnly() {
        let press = KeyRouter.keyPress(from: KeyEvents.flagsChanged(keyCode: 59, flags: .control))
        #expect(press.isModifierOnly)
        #expect(press.modifiers == [.ctrl])
        #expect(press.characters == "")
        #expect(press.charactersIgnoringModifiers == "")
        #expect(press.unshiftedCharacters == "")
        #expect(press.namedKey == nil)
    }
}
