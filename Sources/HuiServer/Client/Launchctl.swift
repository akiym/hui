#if os(macOS)
import Foundation

public enum LaunchctlError: Error, CustomStringConvertible {
    case launchctl(arguments: [String], status: Int32, stderr: String)

    public var description: String {
        switch self {
        case .launchctl(let arguments, let status, let stderr):
            let detail = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            return "launchctl \(arguments.joined(separator: " ")): \(detail) (exit \(status))"
        }
    }
}

package enum Launchctl {
    package static let domain = "gui/\(getuid())"

    @discardableResult
    package static func run(_ arguments: [String]) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        let out = Pipe()
        let err = Pipe()
        process.standardOutput = out
        process.standardError = err
        try process.run()
        // 出力は短いので順に読み切ってから待てばパイプが詰まらない
        let stdout = out.fileHandleForReading.readDataToEndOfFile()
        let stderr = err.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let outText = String(decoding: stdout, as: UTF8.self)
        guard process.terminationStatus == 0 else {
            throw LaunchctlError.launchctl(
                arguments: arguments, status: process.terminationStatus,
                stderr: String(decoding: stderr, as: UTF8.self))
        }
        return outText
    }

    private static func processIsAlive(_ pid: pid_t) -> Bool {
        !(kill(pid, 0) == -1 && errno == ESRCH)
    }

    /// 起動の邪魔をしないよう決して throw しない。失敗は huid.log に残すだけ
    static func removeStale(paths: ServerPaths, stateHash: String) {
        let prefix = LaunchdJob.prefix(stateHash: stateHash)
        // 同時に起動したもう 1 つの hui の、書いたばかりの plist や登録したばかりのジョブを消さないため、
        // 持ち主の pid が生きているものには触らない
        func isLeftover(_ label: String) -> Bool {
            guard let pid = LaunchdJob.pid(ofLabel: label, prefix: prefix) else { return true }
            return !processIsAlive(pid)
        }
        do {
            let listing = try run(["list"])
            for label in LaunchdJob.staleLabels(in: listing, prefix: prefix) where isLeftover(label) {
                do { try bootout(label: label) } catch {
                    DaemonLauncher.appendToLog("hui: could not remove launchd job \(label): \(error)", paths: paths)
                }
            }
        } catch {
            DaemonLauncher.appendToLog("hui: could not list launchd jobs: \(error)", paths: paths)
        }

        let directory = launchdDirectory(paths)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        for name in names {
            guard let label = LaunchdJob.label(ofPlistFileName: name), isLeftover(label) else { continue }
            do { try FileManager.default.removeItem(at: directory.appendingPathComponent(name)) } catch {
                DaemonLauncher.appendToLog("hui: could not remove stale plist \(name): \(error)", paths: paths)
            }
        }
    }

    static func bootstrap(executable: URL, paths: ServerPaths, stateHash: String) throws -> String {
        let label = LaunchdJob.label(stateHash: stateHash, pid: getpid(), nanos: WallClock.nanoseconds())

        let plistURL = try writePlist(
            label: label, contents: LaunchdJob.plist(label: label, executable: executable, paths: paths), paths: paths)
        defer { try? FileManager.default.removeItem(at: plistURL) }

        try run(["bootstrap", domain, plistURL.path])
        return label
    }

    package static func bootstrapPane(label: String, arguments: [String], paths: ServerPaths) throws {
        let plistURL = try writePlist(
            label: label, contents: LaunchdJob.panePlist(label: label, arguments: arguments, logPath: paths.log.path),
            paths: paths)
        defer { try? FileManager.default.removeItem(at: plistURL) }
        try run(["bootstrap", domain, plistURL.path])
    }

    static func bootstrap(plistAt url: URL) throws {
        try run(["bootstrap", domain, url.path])
    }

    static func print(label: String) throws -> String {
        try run(["print", "\(domain)/\(label)"])
    }

    package static func bootout(label: String) throws {
        try run(["bootout", "\(domain)/\(label)"])
    }

    private static func writePlist(label: String, contents: String, paths: ServerPaths) throws -> URL {
        let directory = launchdDirectory(paths)
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let plistURL = directory.appendingPathComponent("\(label).plist")
        guard
            FileManager.default.createFile(
                atPath: plistURL.path, contents: Data(contents.utf8), attributes: [.posixPermissions: 0o600])
        else { throw CocoaError(.fileWriteUnknown) }
        return plistURL
    }

    private static func launchdDirectory(_ paths: ServerPaths) -> URL {
        paths.directory.appendingPathComponent("launchd", isDirectory: true)
    }
}
#endif
