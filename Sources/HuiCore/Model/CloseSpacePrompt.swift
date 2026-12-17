import Foundation

public struct CloseSpacePrompt: Equatable, Sendable {
    public var spaceName: String
    public var cwd: String
    public var home: String

    public init(spaceName: String, cwd: String, home: String) {
        self.spaceName = spaceName
        self.cwd = cwd
        self.home = home
    }

    public static let keepButtonTitle = "Keep Space"
    public static let closeButtonTitle = "Close Space"

    public var message: String {
        "Close the space \"\(spaceName)\"?"
    }

    public var explanation: String {
        let location = cwd.isEmpty ? "the space's directory" : Self.abbreviateHome(cwd, home: home)
        return "This is the last pane in the space. Keep Space opens a new pane in \(location)."
    }

    /// 末尾の `/` は比較の前に落とす。`/Users/xy` を `/Users/x` の子と誤認しないよう、境界は `home + "/"` で判定する
    static func abbreviateHome(_ cwd: String, home: String) -> String {
        let path = trimmingTrailingSlashes(cwd)
        let base = trimmingTrailingSlashes(home)
        // 空の home だと境界が "/" になり、あらゆる絶対パスが ~ 始まりに化ける
        guard !base.isEmpty else { return path }
        if path == base { return "~" }
        if path.hasPrefix(base + "/") { return "~" + path.dropFirst(base.count) }
        return path
    }

    private static func trimmingTrailingSlashes(_ path: String) -> String {
        var result = path
        while result.count > 1 && result.hasSuffix("/") {
            result.removeLast()
        }
        return result
    }
}

public enum CloseSpaceChoice: Equatable, Sendable {
    case keep
    case close
}
