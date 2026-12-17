@testable import HuiCore

func press(_ chars: String, _ mods: Set<Modifier> = [], named: NamedKey? = nil) -> KeyPress {
    KeyPress(
        modifiers: mods, characters: chars, charactersIgnoringModifiers: chars.lowercased(), namedKey: named,
        isModifierOnly: false)
}

/// 既定の prefix(ctrl+t)
let prefixKey = KeyPress(
    modifiers: [.ctrl], characters: "\u{14}", charactersIgnoringModifiers: "t", namedKey: nil, isModifierOnly: false)
let shiftOnly = KeyPress(
    modifiers: [.shift], characters: "", charactersIgnoringModifiers: "", namedKey: nil, isModifierOnly: true)
