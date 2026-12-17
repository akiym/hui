public enum ShellQuote {
    /// POSIX のシェルが 1 語として読む形にする。単引用符の中では何も展開されず、単引用符だけは一度閉じて `\'` を挟む
    public static func single(_ text: String) -> String {
        "'" + text.replacingOccurrences(of: "'", with: #"'\''"#) + "'"
    }
}
