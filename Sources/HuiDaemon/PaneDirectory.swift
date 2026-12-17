import Foundation
import HuiServer

#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

// PaneDirectory の write メソッドがグローバル関数を隠すので、モジュール名付きで呼ぶ
#if canImport(Darwin)
private func sysWrite(_ fd: Int32, _ buf: UnsafeRawPointer?, _ n: Int) -> Int { Darwin.write(fd, buf, n) }
#else
private func sysWrite(_ fd: Int32, _ buf: UnsafeRawPointer?, _ n: Int) -> Int { Glibc.write(fd, buf, n) }
#endif

/// stub がシェルを起こすのに要るもの。環境変数はトークンを含みうるので、plist ではなくこれに載せて stub がすぐ消す
struct PaneSpec: Codable, Equatable {
    /// slave のパス
    var tty: String
    var cwd: String
    /// 実行ファイル
    var path: String
    /// argv[0] を含む
    var argv: [String]
    var env: [String: String]
}

/// huid と stub がファイルでやり取りする、ペインごとのディレクトリ(`<state>/panes/<UUID>.<nanos>/`)
struct PaneDirectory {
    let url: URL

    private static let specName = "spec.json"
    private static let pidName = "pid"
    private static let exitName = "exit"
    private static let errorName = "error"

    static func root(in paths: ServerPaths) -> URL {
        paths.directory.appendingPathComponent("panes", isDirectory: true)
    }

    /// 起動ごとに名前を変えるのは、前の stub が生き残っていても、同じ UUID で開き直したペインの `exit` を書き換えさせないため
    static func create(in paths: ServerPaths, pane: UUID) throws -> PaneDirectory {
        try paths.ensureDirectory()
        let root = root(in: paths)
        try FileManager.default.createDirectory(
            at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path)
        while true {
            let url = root.appendingPathComponent("\(pane.uuidString).\(WallClock.nanoseconds())", isDirectory: true)
            if mkdir(url.path, 0o700) == 0 {
                // umask で狭まることはあっても広がることはないが、0700 にそろえておく
                _ = chmod(url.path, 0o700)
                return PaneDirectory(url: url)
            }
            let err = errno
            guard err == EEXIST else { throw POSIXError(POSIXErrorCode(rawValue: err) ?? .EIO) }
        }
    }

    func writeSpec(_ spec: PaneSpec) throws {
        try write(JSONEncoder().encode(spec), to: Self.specName)
    }

    /// 先に rename で自分のものにしてから読む。huid の removeSpec と競っても、シェルを起こすのはどちらか一方だけになる。
    /// spec が無ければ nil、あったのに読めなければ throw
    func takeSpec() throws -> PaneSpec? {
        let taken = file(".\(Self.specName).taken.\(getpid())")
        guard rename(file(Self.specName).path, taken.path) == 0 else { return nil }
        defer { unlink(taken.path) }
        return try JSONDecoder().decode(PaneSpec.self, from: Data(contentsOf: taken))
    }

    /// 消せなければ false。stub がもう持っていったということ
    @discardableResult
    func removeSpec() -> Bool {
        unlink(file(Self.specName).path) == 0
    }

    func writePIDs(shell: pid_t, stub: pid_t) throws {
        try write(Data("\(shell) \(stub)\n".utf8), to: Self.pidName)
    }

    func readPIDs() -> (shell: pid_t, stub: pid_t)? {
        let fields = read(Self.pidName)?.split(separator: " ") ?? []
        guard fields.count == 2, let shell = pid_t(fields[0]), let stub = pid_t(fields[1]) else { return nil }
        return (shell, stub)
    }

    func writeExit(rawStatus: Int32) throws {
        try write(Data("\(rawStatus)\n".utf8), to: Self.exitName)
    }

    func readExit() -> ExitStatus? {
        guard let text = read(Self.exitName), let raw = Int32(text) else { return nil }
        return ExitStatus(waitStatus: raw)
    }

    func writeError(_ message: String) {
        try? write(Data("\(message)\n".utf8), to: Self.errorName)
    }

    func readError() -> String? {
        read(Self.errorName)
    }

    func remove() {
        try? FileManager.default.removeItem(at: url)
    }

    private func file(_ name: String) -> URL {
        url.appendingPathComponent(name, isDirectory: false)
    }

    private func read(_ name: String) -> String? {
        let url = file(name)
        // 生きているペインごとに周期的に呼ばれ、たいていは無い。無いたびに Data(contentsOf:) が NSError を作るのを避ける
        guard access(url.path, F_OK) == 0, let data = try? Data(contentsOf: url) else { return nil }
        return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 一時ファイルに書いて rename するので、読み手が書きかけの中身を見ることはない
    private func write(_ data: Data, to name: String) throws {
        let temporary = file(".\(name).\(getpid()).tmp")
        let fd = open(temporary.path, O_WRONLY | O_CREAT | O_TRUNC | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        var failure: Int32 = 0
        data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            var offset = 0
            while offset < raw.count {
                let n = sysWrite(fd, raw.baseAddress! + offset, raw.count - offset)
                if n > 0 {
                    offset += n
                } else if n < 0, errno == EINTR {
                    continue
                } else {
                    failure = n < 0 ? errno : EIO
                    return
                }
            }
        }
        _ = close(fd)
        guard failure == 0, rename(temporary.path, file(name).path) == 0 else {
            let err = failure != 0 ? failure : errno
            unlink(temporary.path)
            throw POSIXError(POSIXErrorCode(rawValue: err) ?? .EIO)
        }
    }
}
