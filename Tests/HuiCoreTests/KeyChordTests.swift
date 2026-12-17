import Testing

@testable import HuiCore

@Test func parsesModifiersAliasesAndNamedKeys() throws {
    #expect(try KeyChord.parse("Ctrl+T") == KeyChord(modifiers: [.ctrl], key: .character("t")))
    #expect(try KeyChord.parse("opt+shift+comma") == KeyChord(modifiers: [.alt, .shift], key: .named(.comma)))
    #expect(
        try KeyChord.parse("control+option+command+x")
            == KeyChord(modifiers: [.ctrl, .alt, .cmd], key: .character("x")))
    #expect(try KeyChord.parse("  cmd+Enter ") == KeyChord(modifiers: [.cmd], key: .named(.enter)))
    #expect(try KeyChord.parse("%") == KeyChord(modifiers: [], key: .character("%")))
    #expect(try KeyChord.parse("\"") == KeyChord(modifiers: [], key: .character("\"")))
}

@Test func parseErrors() {
    #expect(throws: KeyChordError.unknownKey("foo")) { try KeyChord.parse("ctrl+foo") }
    #expect(throws: KeyChordError.missingKey) { try KeyChord.parse("ctrl+") }
    #expect(throws: KeyChordError.missingKey) { try KeyChord.parse("ctrl++") }
    #expect(throws: KeyChordError.empty) { try KeyChord.parse("   ") }
    #expect(throws: KeyChordError.unknownModifier("hyper")) { try KeyChord.parse("hyper+t") }
}

@Test func descriptionRoundTrips() throws {
    for text in ["ctrl+t", "alt+shift+comma", "%", "cmd+enter"] {
        let chord = try KeyChord.parse(text)
        #expect(try KeyChord.parse(chord.description) == chord)
    }
}

@Test func symbolMatchesByTypedCharacterIgnoringShift() throws {
    let press = KeyPress(
        modifiers: [.shift], characters: "%", charactersIgnoringModifiers: "5", namedKey: nil, isModifierOnly: false)
    #expect(try KeyChord.parse("%").matches(press))
    #expect(!(try KeyChord.parse("5").matches(press)))
}

@Test func letterRequiresExactShift() throws {
    let upper = KeyPress(
        modifiers: [.shift], characters: "K", charactersIgnoringModifiers: "k", namedKey: nil, isModifierOnly: false)
    #expect(try KeyChord.parse("shift+k").matches(upper))
    #expect(!(try KeyChord.parse("k").matches(upper)))
    let lower = KeyPress(
        modifiers: [], characters: "k", charactersIgnoringModifiers: "k", namedKey: nil, isModifierOnly: false)
    #expect(try KeyChord.parse("k").matches(lower))
    #expect(!(try KeyChord.parse("shift+k").matches(lower)))
}

@Test func namedPunctuationMatchesTypedCharacter() throws {
    let comma = KeyPress(
        modifiers: [], characters: ",", charactersIgnoringModifiers: ",", namedKey: nil, isModifierOnly: false)
    #expect(try KeyChord.parse("comma").matches(comma))
    #expect(!(try KeyChord.parse("period").matches(comma)))
    let enter = KeyPress(
        modifiers: [], characters: "\r", charactersIgnoringModifiers: "\r", namedKey: .enter, isModifierOnly: false)
    #expect(try KeyChord.parse("enter").matches(enter))
    #expect(!(try KeyChord.parse("tab").matches(enter)))
    #expect(!(try KeyChord.parse("ctrl+enter").matches(enter)))
    let shiftEnter = KeyPress(
        modifiers: [.shift], characters: "\r", charactersIgnoringModifiers: "\r", namedKey: .enter,
        isModifierOnly: false)
    #expect(try KeyChord.parse("shift+enter").matches(shiftEnter))
    #expect(!(try KeyChord.parse("enter").matches(shiftEnter)))
}

@Test func ctrlLetterMatchesEvenWhenCharactersIsControlCode() throws {
    let press = KeyPress(
        modifiers: [.ctrl], characters: "\u{14}", charactersIgnoringModifiers: "t", namedKey: nil, isModifierOnly: false
    )
    #expect(try KeyChord.parse("ctrl+t").matches(press))
    #expect(!(try KeyChord.parse("t").matches(press)))
}

@Test func modifierOnlyPressNeverMatches() throws {
    let press = KeyPress(
        modifiers: [.ctrl], characters: "", charactersIgnoringModifiers: "", namedKey: nil, isModifierOnly: true)
    #expect(!(try KeyChord.parse("ctrl+t").matches(press)))
}

@Test func braceMatchesShiftedBracketPress() throws {
    let press = KeyPress(
        modifiers: [.shift], characters: "{", charactersIgnoringModifiers: "{", namedKey: nil, isModifierOnly: false)
    #expect(try KeyChord.parse("{").matches(press))
    #expect(!(try KeyChord.parse("}").matches(press)))
}

@Test func namedKeyFromMacKeyCode() {
    #expect(NamedKey(macKeyCode: 49) == .space)
    #expect(NamedKey(macKeyCode: 36) == .enter)
    #expect(NamedKey(macKeyCode: 76) == .enter)
    #expect(NamedKey(macKeyCode: 43) == .comma)
    #expect(NamedKey(macKeyCode: 27) == .minus)
    #expect(NamedKey(macKeyCode: 33) == .bracketleft)
    #expect(NamedKey(macKeyCode: 50) == .grave)
    #expect(NamedKey(macKeyCode: 0) == nil)
}

@Test func ctrlSpaceMatchesByNamedKey() throws {
    let press = KeyPress(
        modifiers: [.ctrl], characters: "\u{0}", charactersIgnoringModifiers: " ", namedKey: .space,
        isModifierOnly: false)
    #expect(try KeyChord.parse("ctrl+space").matches(press))
    #expect(!(try KeyChord.parse("space").matches(press)))
}

@Test func altCommaMatchesByNamedKeyOrUnmodifiedCharacter() throws {
    let press = KeyPress(
        modifiers: [.alt], characters: "≤", charactersIgnoringModifiers: ",", namedKey: .comma, isModifierOnly: false)
    #expect(try KeyChord.parse("alt+comma").matches(press))
    #expect(try KeyChord.parse("alt+,").matches(press))
    #expect(!(try KeyChord.parse("comma").matches(press)))
    // keyCode が引けない配列でも charactersIgnoringModifiers で一致する
    let noKeyCode = KeyPress(
        modifiers: [.alt], characters: "≤", charactersIgnoringModifiers: ",", namedKey: nil, isModifierOnly: false)
    #expect(try KeyChord.parse("alt+comma").matches(noKeyCode))
}

@Test func unmodifiedSymbolStillRequiresTypedCharacter() throws {
    // 修飾なしでは従来どおり打鍵文字で比べる(shift+5 の % を "5" に一致させない)
    let press = KeyPress(
        modifiers: [.shift], characters: "%", charactersIgnoringModifiers: "5", namedKey: nil, isModifierOnly: false)
    #expect(!(try KeyChord.parse("5").matches(press)))
    let cmdComma = KeyPress(
        modifiers: [.cmd], characters: ",", charactersIgnoringModifiers: ",", namedKey: .comma, isModifierOnly: false)
    #expect(try KeyChord.parse("cmd+comma").matches(cmdComma))
}

@Test func namedSymbolKeyCodeIsIgnoredWithoutCtrlOrAlt() throws {
    let plain = KeyPress(
        modifiers: [], characters: "w", charactersIgnoringModifiers: "w", namedKey: .comma, isModifierOnly: false)
    #expect(!(try KeyChord.parse("comma").matches(plain)))
    let cmd = KeyPress(
        modifiers: [.cmd], characters: "w", charactersIgnoringModifiers: "w", namedKey: .comma, isModifierOnly: false)
    #expect(!(try KeyChord.parse("cmd+comma").matches(cmd)))
    let cyrillic = KeyPress(
        modifiers: [.ctrl], characters: "\u{0}", charactersIgnoringModifiers: "б", namedKey: .comma,
        isModifierOnly: false)
    #expect(try KeyChord.parse("ctrl+comma").matches(cyrillic))
    let dvorak = KeyPress(
        modifiers: [.ctrl], characters: "\u{17}", charactersIgnoringModifiers: "w", namedKey: .comma,
        isModifierOnly: false)
    #expect(!(try KeyChord.parse("ctrl+comma").matches(dvorak)))
}

@Test func shiftedNamedSymbolFollowsTypedCharacterUnlessCtrlOrAlt() throws {
    let plain = KeyPress(
        modifiers: [.shift], characters: "<", charactersIgnoringModifiers: "<", namedKey: .comma, isModifierOnly: false)
    #expect(!(try KeyChord.parse("shift+comma").matches(plain)))
    #expect(!(try KeyChord.parse("comma").matches(plain)))
    let ctrl = KeyPress(
        modifiers: [.ctrl, .shift], characters: "\u{0}", charactersIgnoringModifiers: "Б", namedKey: .comma,
        isModifierOnly: false)
    #expect(try KeyChord.parse("ctrl+shift+comma").matches(ctrl))
    #expect(!(try KeyChord.parse("ctrl+comma").matches(ctrl)))
}

@Test func namedSymbolMatchesShiftedKeyOnOtherLayouts() throws {
    let press = KeyPress(
        modifiers: [.shift], characters: "=", charactersIgnoringModifiers: "=", namedKey: .minus, isModifierOnly: false)
    #expect(try KeyChord.parse("equal").matches(press))
}

@Test func shiftChordMatchesUnshiftedCharacterOfTheKey() throws {
    // US 配列の ctrl+shift+, は charactersIgnoringModifiers も "<" になるので、修飾なしの文字で比べる
    let ctrlShiftComma = KeyPress(
        modifiers: [.ctrl, .shift], characters: "<", charactersIgnoringModifiers: "<",
        namedKey: .comma, isModifierOnly: false, unshiftedCharacters: ",")
    #expect(try KeyChord.parse("ctrl+shift+comma").matches(ctrlShiftComma))
    #expect(try KeyChord.parse("ctrl+shift+,").matches(ctrlShiftComma))
    #expect(!(try KeyChord.parse("ctrl+comma").matches(ctrlShiftComma)))
    #expect(!(try KeyChord.parse("ctrl+shift+period").matches(ctrlShiftComma)))

    let shiftComma = KeyPress(
        modifiers: [.shift], characters: "<", charactersIgnoringModifiers: "<",
        namedKey: .comma, isModifierOnly: false, unshiftedCharacters: ",")
    #expect(try KeyChord.parse("shift+comma").matches(shiftComma))
    #expect(!(try KeyChord.parse("comma").matches(shiftComma)))

    // Dvorak の ctrl+shift+W (keyCode 43) は修飾なしの文字が w なので comma にならない
    let dvorak = KeyPress(
        modifiers: [.ctrl, .shift], characters: "W", charactersIgnoringModifiers: "W",
        namedKey: .comma, isModifierOnly: false, unshiftedCharacters: "w")
    #expect(!(try KeyChord.parse("ctrl+shift+comma").matches(dvorak)))
}
