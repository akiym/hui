public enum WorkspaceLabel {
    public static func make(cwd: String, home: String, repoRoot: String?) -> String {
        let cwd = trimmingTrailingSlashes(cwd)
        if cwd == trimmingTrailingSlashes(home) { return "~" }
        if let name = repoRoot.flatMap(lastComponent) { return name }
        return lastComponent(cwd) ?? cwd
    }

    // "/" 自身は空にせず残す。末尾の "/" の有無で ~ 判定がずれないようにするため。
    private static func trimmingTrailingSlashes(_ path: String) -> String {
        var trimmed = Substring(path)
        while trimmed.count > 1, trimmed.hasSuffix("/") { trimmed = trimmed.dropLast() }
        return String(trimmed)
    }

    private static func lastComponent(_ path: String) -> String? {
        path.split(separator: "/").last.map(String.init)
    }
}
