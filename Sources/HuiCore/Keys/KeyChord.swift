// キーの表記は herdr の src/config/keybinds.rs から移植(Apache-2.0、NOTICE 参照)
import Foundation

public enum Modifier: String, Sendable {
    case ctrl, alt, shift, cmd
}

public enum NamedKey: String, Sendable {
    case space, enter, tab, escape, backspace, delete, up, down, left, right
    case comma, minus, period, slash, semicolon, quote, backslash
    case bracketleft, bracketright, equal, grave

    public var character: Character? {
        switch self {
        case .space: " "
        case .comma: ","
        case .minus: "-"
        case .period: "."
        case .slash: "/"
        case .semicolon: ";"
        case .quote: "'"
        case .backslash: "\\"
        case .bracketleft: "["
        case .bracketright: "]"
        case .equal: "="
        case .grave: "`"
        case .enter, .tab, .escape, .backspace, .delete, .up, .down, .left, .right: nil
        }
    }
}

extension NamedKey {
    /// ANSI 配列の仮想キーコード。記号キーの位置は配列で変わるため、
    /// 文字を持つキーでは、打鍵文字でキーを判別できない非ラテン配列での補助にだけ使う
    public init?(macKeyCode: UInt16) {
        switch macKeyCode {
        case 49: self = .space
        case 36, 76: self = .enter
        case 48: self = .tab
        case 53: self = .escape
        case 51: self = .backspace
        case 117: self = .delete
        case 126: self = .up
        case 125: self = .down
        case 123: self = .left
        case 124: self = .right
        case 43: self = .comma
        case 27: self = .minus
        case 47: self = .period
        case 44: self = .slash
        case 41: self = .semicolon
        case 39: self = .quote
        case 42: self = .backslash
        case 33: self = .bracketleft
        case 30: self = .bracketright
        case 24: self = .equal
        case 50: self = .grave
        default: return nil
        }
    }
}

public enum Key: Hashable, Sendable {
    case character(Character)
    case named(NamedKey)
}

public enum KeyChordError: Error, Equatable {
    case empty
    case unknownModifier(String)
    case unknownKey(String)
    case missingKey
}

public struct KeyChord: Hashable, Sendable {
    public var modifiers: Set<Modifier>
    public var key: Key

    public init(modifiers: Set<Modifier>, key: Key) {
        self.modifiers = modifiers
        self.key = key
    }

    public static func parse(_ text: String) throws(KeyChordError) -> KeyChord {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { throw .empty }

        // 最後の "+" 以降をキーとみなすため "ctrl++" は missingKey になる
        let parts = trimmed.split(separator: "+", omittingEmptySubsequences: false).map(String.init)
        let keyText = parts[parts.count - 1].trimmingCharacters(in: .whitespaces)
        if keyText.isEmpty { throw .missingKey }

        var modifiers: Set<Modifier> = []
        for raw in parts.dropLast() {
            let name = raw.trimmingCharacters(in: .whitespaces).lowercased()
            switch name {
            case "ctrl", "control": modifiers.insert(.ctrl)
            case "alt", "option", "opt": modifiers.insert(.alt)
            case "shift": modifiers.insert(.shift)
            case "cmd", "command": modifiers.insert(.cmd)
            default: throw .unknownModifier(name)
            }
        }

        if keyText.count == 1, let c = keyText.first {
            return KeyChord(modifiers: modifiers, key: .character(Character(c.lowercased())))
        }
        guard let named = NamedKey(rawValue: keyText.lowercased()) else {
            throw .unknownKey(keyText)
        }
        return KeyChord(modifiers: modifiers, key: .named(named))
    }

    public var description: String {
        let order: [Modifier] = [.ctrl, .alt, .shift, .cmd]
        let mods = order.filter { modifiers.contains($0) }.map(\.rawValue)
        let keyText: String
        switch key {
        case .character(let c): keyText = String(c)
        case .named(let n): keyText = n.rawValue
        }
        return (mods + [keyText]).joined(separator: "+")
    }
}

public struct KeyPress: Sendable {
    public var modifiers: Set<Modifier>
    public var characters: String
    public var charactersIgnoringModifiers: String
    public var namedKey: NamedKey?
    public var isModifierOnly: Bool
    /// 修飾キーを全て外したときにそのキーが打つ文字。
    public var unshiftedCharacters: String

    public init(
        modifiers: Set<Modifier>,
        characters: String,
        charactersIgnoringModifiers: String,
        namedKey: NamedKey?,
        isModifierOnly: Bool,
        unshiftedCharacters: String = ""
    ) {
        self.modifiers = modifiers
        self.characters = characters
        self.charactersIgnoringModifiers = charactersIgnoringModifiers
        self.namedKey = namedKey
        self.isModifierOnly = isModifierOnly
        self.unshiftedCharacters = unshiftedCharacters
    }
}

extension KeyChord {
    public func matches(_ press: KeyPress) -> Bool {
        if press.isModifierOnly { return false }
        let nonShift: Set<Modifier> = [.ctrl, .alt, .cmd]
        guard modifiers.intersection(nonShift) == press.modifiers.intersection(nonShift) else { return false }
        let shiftMatches = modifiers.contains(.shift) == press.modifiers.contains(.shift)

        let target: Character
        switch key {
        case .named(let named):
            guard let c = named.character else {
                return press.namedKey == named && shiftMatches
            }
            // 記号キーの位置は配列で異なる (Dvorak の w は keyCode 43) ので文字を優先する。
            // keyCode は ctrl / alt 併用で、修飾なしの文字が空か非 ASCII (キリル文字など) の配列でだけ頼る
            if press.namedKey == named, shiftMatches,
                press.modifiers.contains(.ctrl) || press.modifiers.contains(.alt),
                press.charactersIgnoringModifiers.isEmpty
                    || press.charactersIgnoringModifiers.unicodeScalars.contains(where: { !$0.isASCII })
            {
                return true
            }
            target = c
        case .character(let c):
            target = c
        }

        // ctrl 併用時は characters が制御コードになるため、英数字は修飾なしの文字で比較する。
        // 記号は shift で打鍵文字が変わる (shift+5 → %) ので、実際に入力された文字で比較し shift は無視する
        if target.isASCII, target.isLetter || target.isNumber {
            return press.charactersIgnoringModifiers.lowercased() == String(target) && shiftMatches
        }
        if press.characters == String(target) { return true }
        // ctrl は NUL などの制御コード、alt は "≤" のような合成文字を characters に入れるため
        if press.modifiers.contains(.ctrl) || press.modifiers.contains(.alt),
            press.charactersIgnoringModifiers == String(target)
        {
            return true
        }
        // shift+comma のように shift を明示した chord は、shift で変わった打鍵文字 ("<") ではなく
        // そのキーの素の文字で比べる。charactersIgnoringModifiers は shift を外さないのでここでは使えない
        if modifiers.contains(.shift), press.modifiers.contains(.shift) {
            return press.unshiftedCharacters == String(target)
        }
        return false
    }
}
