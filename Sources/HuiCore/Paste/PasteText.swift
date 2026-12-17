// Ghostty v1.4.0 macos/Sources/Ghostty/Ghostty.Shell.swift と macos/Sources/Helpers/Extensions/NSPasteboard+Extension.swift から移植(MIT)
import Foundation

public enum PasteItem: Equatable, Sendable {
    case file(path: String)
    case text(String)
}

public enum PasteText {
    // 先頭の \ を先に置き換える。後の置換で足したバックスラッシュまで二重にしないため
    private static let escapeCharacters = "\\ ()[]{}<>\"'`!#$&;|*?\t"

    /// シェルで意味を持つ文字の前にバックスラッシュを置く。端末の入力位置にパスを差し込むためのもの
    public static func escape(_ path: String) -> String {
        var result = path
        for char in escapeCharacters {
            // 既定の検索は結合文字と組になった記号を見つけられず、エスケープされないまま残るので literal で比較する
            result = result.replacingOccurrences(of: String(char), with: "\\\(char)", options: .literal)
        }
        return result
    }

    /// Unicode の一般カテゴリが制御(Cc)の文字を含むか。改行やタブのほか、ESC、^U、DEL、U+0080〜U+009F が当たる
    public static func containsControlCharacters(_ s: String) -> Bool {
        s.unicodeScalars.contains { $0.properties.generalCategory == .control }
    }

    /// ファイルはエスケープしたパス、文字列はそのまま、半角スペース区切り。貼るものが無ければ nil。
    /// パスに制御文字を含むファイルが 1 つでもあれば、一部だけ貼らず全体を nil にする。改行は後ろをコマンドとして実行させ、
    /// ESC や ^U は libghostty が空白に置き換えてエスケープ済みのパスを割る。bracketed paste では確認も出ず、エスケープでも防げない
    public static func join(_ items: [PasteItem]) -> String? {
        guard !items.isEmpty else { return nil }
        for case .file(let path) in items where containsControlCharacters(path) {
            return nil
        }
        return items.map { item in
            switch item {
            case .file(let path): escape(path)
            case .text(let text): text
            }
        }.joined(separator: " ")
    }
}
