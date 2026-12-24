import Foundation

public enum VisibleText {
    /// 画面に出ない文字と並びを変える文字を <U+202E> の形にする。人が読んで許可した文と、agent に渡る文を同じにするため。
    /// 改行とタブは、`multiline` のときだけそのまま残す
    public static func escaping(_ text: String, multiline: Bool) -> String {
        var result = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            if multiline, scalar == "\n" || scalar == "\t" {
                result.append(scalar)
            } else if isHidden(scalar) {
                let hex = String(scalar.value, radix: 16, uppercase: true)
                let padded = String(repeating: "0", count: max(0, 4 - hex.count)) + hex
                result.append(contentsOf: "<U+\(padded)>".unicodeScalars)
            } else {
                result.append(scalar)
            }
        }
        return String(result)
    }

    private static func isHidden(_ scalar: Unicode.Scalar) -> Bool {
        // 絵文字の見た目を選ぶだけの異体字セレクタ。ふつうの文に混ざるので騒がない
        if scalar.value == 0xFE0E || scalar.value == 0xFE0F { return false }
        switch scalar.properties.generalCategory {
        case .control, .format, .lineSeparator, .paragraphSeparator, .privateUse, .unassigned: return true
        default: return scalar.properties.isDefaultIgnorableCodePoint
        }
    }
}
