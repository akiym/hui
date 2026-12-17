import AppKit
import Carbon
import GhosttyKit
import Testing

@testable import hui

@MainActor
@Suite struct KeyEventTests {
    @Test func modsMapEachFlag() {
        #expect(NSEvent.ghosttyMods([]).rawValue == GHOSTTY_MODS_NONE.rawValue)
        #expect(NSEvent.ghosttyMods(.shift).rawValue == GHOSTTY_MODS_SHIFT.rawValue)
        #expect(NSEvent.ghosttyMods(.control).rawValue == GHOSTTY_MODS_CTRL.rawValue)
        #expect(NSEvent.ghosttyMods(.option).rawValue == GHOSTTY_MODS_ALT.rawValue)
        #expect(NSEvent.ghosttyMods(.command).rawValue == GHOSTTY_MODS_SUPER.rawValue)
        #expect(NSEvent.ghosttyMods(.capsLock).rawValue == GHOSTTY_MODS_CAPS.rawValue)
    }

    @Test func rightSideDeviceBitsAreMapped() {
        let flags = NSEvent.ModifierFlags(rawValue: NSEvent.ModifierFlags.shift.rawValue | UInt(NX_DEVICERSHIFTKEYMASK))
        #expect(NSEvent.ghosttyMods(flags).rawValue == GHOSTTY_MODS_SHIFT.rawValue | GHOSTTY_MODS_SHIFT_RIGHT.rawValue)
    }

    @Test func modifierFlagsRoundTrip() {
        let mods = ghostty_input_mods_e(
            GHOSTTY_MODS_SHIFT.rawValue | GHOSTTY_MODS_CTRL.rawValue | GHOSTTY_MODS_ALT.rawValue
                | GHOSTTY_MODS_SUPER.rawValue)
        #expect(NSEvent.modifierFlags(from: mods) == [.shift, .control, .option, .command])
    }

    @Test func keyCarriesKeycodeAndDropsNonTranslatingConsumedMods() {
        let event = KeyEvents.down("a", keyCode: KeyEvents.keyCodeA, flags: [.control, .command])
        let translation = ghostty_input_mods_e(
            GHOSTTY_MODS_SHIFT.rawValue | GHOSTTY_MODS_CTRL.rawValue | GHOSTTY_MODS_SUPER.rawValue)
        let key = event.ghosttyKey(action: GHOSTTY_ACTION_PRESS, translationMods: translation)
        #expect(key.action == GHOSTTY_ACTION_PRESS)
        #expect(key.keycode == UInt32(KeyEvents.keyCodeA))
        #expect(key.mods.rawValue == GHOSTTY_MODS_CTRL.rawValue | GHOSTTY_MODS_SUPER.rawValue)
        #expect(key.consumed_mods.rawValue == GHOSTTY_MODS_SHIFT.rawValue)
        #expect(key.unshifted_codepoint == UInt32(UnicodeScalar("a").value))
        #expect(key.text == nil)
        #expect(!key.composing)
    }

    @Test func controlCharacterIsSentWithoutControl() {
        let event = KeyEvents.down("\u{01}", ignoringModifiers: "a", keyCode: KeyEvents.keyCodeA, flags: .control)
        #expect(event.ghosttyCharacters == "a")
    }

    @Test func functionKeyCharactersAreDropped() {
        let event = KeyEvents.down("\u{F700}", keyCode: 126)
        #expect(event.ghosttyCharacters == nil)
    }

    @Test func plainCharactersPassThrough() {
        #expect(KeyEvents.down("a", keyCode: KeyEvents.keyCodeA).ghosttyCharacters == "a")
        #expect(KeyEvents.down("あ", keyCode: KeyEvents.keyCodeA).ghosttyCharacters == "あ")
    }

    @Test func keyEventTextDropsControlAndEmpty() {
        #expect("\u{01}".keyEventText == nil)
        #expect("".keyEventText == nil)
        #expect("a".keyEventText == "a")
        #expect(" ".keyEventText == " ")
    }
}
