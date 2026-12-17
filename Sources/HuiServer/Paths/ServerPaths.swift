import Foundation

public struct ServerPaths: Equatable, Sendable {
    /// 設定・ghostty の設定・状態ファイルの置き場をまとめて切り替える変数。個別に切り替えられると中途半端な隔離ができてしまうので、これ 1 つだけにする。
    /// 隔離したテスト環境で本物の huid と socket を取り合わないよう、huid の置き場もこれに従う
    package static let testRootVariable = "HUI_TEST_ROOT"

    public var directory: URL

    public var socket: URL { directory.appendingPathComponent("huid.sock", isDirectory: false) }
    public var log: URL { directory.appendingPathComponent("huid.log", isDirectory: false) }
    public var lock: URL { directory.appendingPathComponent("huid.lock", isDirectory: false) }

    public init(directory: URL) {
        self.directory = directory
    }

    public static func resolve(environment: [String: String], homeDirectory: URL) -> ServerPaths {
        if let root = environment[testRootVariable], !root.isEmpty {
            return ServerPaths(
                directory: URL(fileURLWithPath: root, isDirectory: true)
                    .appendingPathComponent("state", isDirectory: true)
            )
        }
        return ServerPaths(
            directory:
                homeDirectory
                .appendingPathComponent(".local", isDirectory: true)
                .appendingPathComponent("state", isDirectory: true)
                .appendingPathComponent("hui", isDirectory: true)
        )
    }

    public static var current: ServerPaths {
        resolve(
            environment: ProcessInfo.processInfo.environment,
            homeDirectory: FileManager.default.homeDirectoryForCurrentUser
        )
    }

    public func ensureDirectory() throws {
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        // 既にあるディレクトリには attributes が効かない。hui が状態ファイルのために先に作っていても 0700 にそろえる
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
    }
}
