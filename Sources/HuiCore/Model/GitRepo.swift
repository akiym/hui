import Foundation

public enum GitRepo {
    public static func root(containing cwd: String) -> String? {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: cwd, isDirectory: &isDir), isDir.boolValue else { return nil }

        // deletingLastPathComponent() は末尾が . や .. だと取り除かず ".." を足すので、先に正規化しないと遡上が終わらない。
        var dir = URL(fileURLWithPath: cwd, isDirectory: true).standardizedFileURL
        while true {
            if hasGitMarker(in: dir, fm) { return dir.path }
            // macOS の Foundation は "/" の親を "/.." と返すので、親の比較だけでは止まらない。
            if dir.path == "/" { return nil }
            let parent = dir.deletingLastPathComponent()
            if parent.path == dir.path { return nil }
            dir = parent
        }
    }

    // HEAD の無い空の .git ディレクトリはリポジトリとみなさない(別物が同名で置かれている場合の誤検知を避ける)。
    private static func hasGitMarker(in dir: URL, _ fm: FileManager) -> Bool {
        let git = dir.appendingPathComponent(".git")
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: git.path, isDirectory: &isDir) else { return false }
        if isDir.boolValue {
            var headIsDir: ObjCBool = false
            let head = git.appendingPathComponent("HEAD").path
            return fm.fileExists(atPath: head, isDirectory: &headIsDir) && !headIsDir.boolValue
        }
        // FIFO などを開くと読み込みで永久にブロックし得るので通常ファイル以外は読まない。
        guard (try? fm.attributesOfItem(atPath: git.path))?[.type] as? FileAttributeType == .typeRegular else {
            return false
        }
        guard let handle = FileHandle(forReadingAtPath: git.path) else { return false }
        defer { try? handle.close() }
        let prefix = (try? handle.read(upToCount: 7)) ?? Data()
        return String(decoding: prefix, as: UTF8.self) == "gitdir:"
    }
}
