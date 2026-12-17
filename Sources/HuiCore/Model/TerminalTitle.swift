import Foundation

public enum TerminalTitle {
    public static func stripped(_ title: String) -> String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let chars = Array(trimmed)
        guard chars.count >= 2, isSpinner(chars[0]), chars[1].isWhitespace else { return trimmed }
        return String(chars.dropFirst(2)).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// スピナーのコマだけが違うタイトルは同じ表示になる。agent は動いている間タイトルの先頭を毎秒何度も描き換える
    public static func showsSame(_ a: String, _ b: String) -> Bool {
        a == b || stripped(a) == stripped(b)
    }

    /// agent が名前の付く前に出す既定のタイトル(Claude Code の "Claude Code" など)なら nil
    public static func sessionName(_ title: String, kind: AgentKind) -> String? {
        let base = stripped(title)
        let name: String
        switch kind {
        case .claude:
            name = base == "Claude Code" ? "" : base
        case .opencode:
            if base == "OpenCode" {
                name = ""
            } else if base.hasPrefix("OC | ") {
                name = String(base.dropFirst("OC | ".count))
            } else {
                name = base
            }
        case .codex:
            // codex の既定のタイトル項目は activity, thread-name, project-name の順で、最後は常にプロジェクト名
            var parts = base.components(separatedBy: " | ")
            if let first = parts.first, codexActionRequired.contains(first) {
                parts.removeFirst()
            }
            name = parts.dropLast().joined(separator: " | ")
        case .pi:
            // pi の既定のタイトルは "π - <セッション名> - <cwd の末尾>" で、名前が無ければ "π - <cwd の末尾>"。
            // 名前も cwd も " - " を含みうるので、最後の項目を常に cwd とみなす
            if base.hasPrefix(piPrefix) {
                let parts = base.dropFirst(piPrefix.count).components(separatedBy: " - ")
                name = parts.dropLast().joined(separator: " - ")
            } else {
                name = base
            }
        case .other:
            // どの agent か分からないので、既定のタイトルを見分けて除くことはできない
            name = base
        }
        return name.isEmpty ? nil : name
    }

    private static let piPrefix = "π - "

    // 承認待ちの表示は点滅して [ ! ] と [ . ] を行き来し、マイク入力中は先頭に ● が付く
    private static let codexActionRequired: Set<String> = [
        "[ ! ] Action Required", "[ . ] Action Required",
        "● [ ! ] Action Required", "● [ . ] Action Required",
    ]

    private static func isSpinner(_ c: Character) -> Bool {
        guard c.unicodeScalars.count == 1, let v = c.unicodeScalars.first?.value else { return false }
        switch v {
        case 0x2800...0x28FF, 0x25D0...0x25D3: return true
        case 0x2733, 0x2736, 0x273B, 0x273D, 0x002A, 0x00B7: return true
        default: return false
        }
    }
}
