import Foundation

enum GhosttyTestConfig {
    // surface の command は hui が hui-attach を渡すので、シェルの指定は hui の設定側で行う。
    // 利用者の initial-command は最初の surface で command より優先され、input も最初に打ち込まれるので、空にして外す
    static let contents = "confirm-close-surface = false\ninitial-command = \ninput = \n"

    /// <root>/ghostty/config に書いてその URL を返す
    @discardableResult static func write(into root: URL) throws -> URL {
        let directory = root.appendingPathComponent("ghostty", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appendingPathComponent("config")
        try contents.write(to: file, atomically: true, encoding: .utf8)
        return file
    }
}
