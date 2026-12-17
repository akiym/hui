// Ghostty v1.4.0 macos/Sources/Ghostty/Ghostty.Input.swift, NSEvent+Extension.swift から移植(MIT)
import AppKit
import Carbon
import GhosttyKit

extension NSEvent {
    var ghosttyMods: ghostty_input_mods_e {
        NSEvent.ghosttyMods(modifierFlags)
    }

    static func ghosttyMods(_ flags: NSEvent.ModifierFlags) -> ghostty_input_mods_e {
        var mods: UInt32 = GHOSTTY_MODS_NONE.rawValue

        if flags.contains(.shift) { mods |= GHOSTTY_MODS_SHIFT.rawValue }
        if flags.contains(.control) { mods |= GHOSTTY_MODS_CTRL.rawValue }
        if flags.contains(.option) { mods |= GHOSTTY_MODS_ALT.rawValue }
        if flags.contains(.command) { mods |= GHOSTTY_MODS_SUPER.rawValue }
        if flags.contains(.capsLock) { mods |= GHOSTTY_MODS_CAPS.rawValue }

        // 左右の区別は ModifierFlags の公開 API に無く、デバイス依存ビットからしか取れない
        let rawFlags = flags.rawValue
        if rawFlags & UInt(NX_DEVICERSHIFTKEYMASK) != 0 { mods |= GHOSTTY_MODS_SHIFT_RIGHT.rawValue }
        if rawFlags & UInt(NX_DEVICERCTLKEYMASK) != 0 { mods |= GHOSTTY_MODS_CTRL_RIGHT.rawValue }
        if rawFlags & UInt(NX_DEVICERALTKEYMASK) != 0 { mods |= GHOSTTY_MODS_ALT_RIGHT.rawValue }
        if rawFlags & UInt(NX_DEVICERCMDKEYMASK) != 0 { mods |= GHOSTTY_MODS_SUPER_RIGHT.rawValue }

        return ghostty_input_mods_e(mods)
    }

    static func modifierFlags(from mods: ghostty_input_mods_e) -> NSEvent.ModifierFlags {
        var flags = NSEvent.ModifierFlags(rawValue: 0)
        if mods.rawValue & GHOSTTY_MODS_SHIFT.rawValue != 0 { flags.insert(.shift) }
        if mods.rawValue & GHOSTTY_MODS_CTRL.rawValue != 0 { flags.insert(.control) }
        if mods.rawValue & GHOSTTY_MODS_ALT.rawValue != 0 { flags.insert(.option) }
        if mods.rawValue & GHOSTTY_MODS_SUPER.rawValue != 0 { flags.insert(.command) }
        return flags
    }

    /// `text` と `composing` は設定しない。`text` は C 文字列で寿命を管理できないので呼び出し側が `withCString` の中で詰める
    func ghosttyKey(
        action: ghostty_input_action_e,
        translationMods: ghostty_input_mods_e
    ) -> ghostty_input_key_s {
        var key = ghostty_input_key_s()
        key.action = action
        key.keycode = UInt32(keyCode)
        key.text = nil
        key.composing = false
        key.mods = ghosttyMods

        // macOS は文字の生成に使われた修飾キーを教えてくれないので、control と command は文字変換に寄与しないとみなす
        let nonTranslating = GHOSTTY_MODS_CTRL.rawValue | GHOSTTY_MODS_SUPER.rawValue
        key.consumed_mods = ghostty_input_mods_e(translationMods.rawValue & ~nonTranslating)

        // charactersIgnoringModifiers は control 押下時に挙動が変わるため、修飾なしで文字を引き直す
        key.unshifted_codepoint = 0
        if type == .keyDown || type == .keyUp {
            if let chars = characters(byApplyingModifiers: []),
                let codepoint = chars.unicodeScalars.first
            {
                key.unshifted_codepoint = codepoint.value
            }
        }

        return key
    }

    /// control 文字は Ghostty の KeyEncoder が自前で符号化するので、control を外した文字を渡す
    var ghosttyCharacters: String? {
        guard let characters else { return nil }

        if characters.count == 1,
            let scalar = characters.unicodeScalars.first
        {
            if scalar.value < 0x20 {
                return self.characters(byApplyingModifiers: modifierFlags.subtracting(.control))
            }

            // 私用領域の単独文字はファンクションキーで、端末に文字として送ってはいけない
            if scalar.value >= 0xF700 && scalar.value <= 0xF8FF {
                return nil
            }
        }

        return characters
    }
}

extension String {
    /// control 文字は key の enum から符号化させるため、key event の text には載せない
    var keyEventText: String? {
        guard let scalar = unicodeScalars.first, scalar.value >= 0x20 else { return nil }
        return self
    }
}

enum KeyboardLayout {
    static var id: String? {
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
            let raw = TISGetInputSourceProperty(source, kTISPropertyInputSourceID)
        else {
            return nil
        }
        return Unmanaged<CFString>.fromOpaque(raw).takeUnretainedValue() as String
    }
}
