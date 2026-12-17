public enum ClipboardMime {
    /// libghostty の isTextMime と同じ一覧。完全一致
    public static func isText(_ mime: String) -> Bool {
        textMimes.contains(mime)
    }

    private static let textMimes: Set<String> = [
        "text/plain", "text/plain;charset=utf-8", "UTF8_STRING", "TEXT", "STRING",
    ]
}
