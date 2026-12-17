import AppKit

@MainActor enum KeyEvents {
    /// keyDown を合成する。keyCode は US / JIS で同じ位置のキーだけ使う
    static func down(
        _ characters: String, ignoringModifiers: String? = nil, keyCode: UInt16, flags: NSEvent.ModifierFlags = []
    ) -> NSEvent {
        NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: flags,
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            characters: characters,
            charactersIgnoringModifiers: ignoringModifiers ?? characters,
            isARepeat: false,
            keyCode: keyCode)!
    }

    static func up(
        _ characters: String, ignoringModifiers: String? = nil, keyCode: UInt16, flags: NSEvent.ModifierFlags = []
    ) -> NSEvent {
        NSEvent.keyEvent(
            with: .keyUp,
            location: .zero,
            modifierFlags: flags,
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            characters: characters,
            charactersIgnoringModifiers: ignoringModifiers ?? characters,
            isARepeat: false,
            keyCode: keyCode)!
    }

    static func flagsChanged(keyCode: UInt16, flags: NSEvent.ModifierFlags) -> NSEvent {
        NSEvent.keyEvent(
            with: .flagsChanged,
            location: .zero,
            modifierFlags: flags,
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            characters: "",
            charactersIgnoringModifiers: "",
            isARepeat: false,
            keyCode: keyCode)!
    }

    /// 既定の prefix(ctrl+t)
    static var defaultPrefix: NSEvent {
        down("\u{14}", ignoringModifiers: "t", keyCode: keyCodeT, flags: .control)
    }

    /// 既定の split_vertical(prefix の後の %)
    static var percent: NSEvent {
        down("%", keyCode: keyCode5, flags: .shift)
    }

    static let keyCodeT: UInt16 = 17
    static let keyCode5: UInt16 = 23
    static let keyCodeA: UInt16 = 0
    static let keyCodeB: UInt16 = 11
    static let keyCodeC: UInt16 = 8
    static let keyCodeSpace: UInt16 = 49
    static let keyCodeF: UInt16 = 3
    static let keyCodeEscape: UInt16 = 53
    static let keyCodeBracketLeft: UInt16 = 33
    static let keyCodeJ: UInt16 = 38
    static let keyCodeQ: UInt16 = 12
    static let keyCodeSlash: UInt16 = 44
    static let keyCodeN: UInt16 = 45
}
