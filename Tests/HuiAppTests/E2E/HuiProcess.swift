import CoreGraphics
import Foundation
import Testing

@testable import HuiServer
@testable import hui

/// ビルド済みの hui を HUI_TEST_ROOT 付きで動かす。設定も Ghostty の設定もこの隔離ディレクトリだけを見る
final class HuiProcess {
    let root: URL
    private var app: Process?
    private var appExited: DispatchSemaphore?
    private var job: E2ELaunchd.Job?
    private var jobPID: pid_t?
    /// launchd 経由で起動したときだけ非 nil。ジョブを片付けた後も、テストが `launchctl list` と突き合わせられるよう残す
    private(set) var jobLabel: String?
    var launchedViaLaunchd: Bool { jobLabel != nil }
    private var appStderr: URL { root.appending(path: "app.stderr") }

    var configFile: URL { root.appending(path: "config/config.toml") }
    var stateFile: URL { root.appending(path: "state/session.json") }
    var serverPaths: ServerPaths { ServerPaths(directory: root.appending(path: "state")) }

    var pid: pid_t { jobPID ?? app?.processIdentifier ?? 0 }

    /// 既定ではユーザーの shell 設定やプロンプトに左右されないよう、素の対話 bash を起動する設定を書く
    init(writeShellConfig: Bool = true) throws {
        root = try shortTemporaryDirectory()
        try GhosttyTestConfig.write(into: root)
        if writeShellConfig {
            try FileManager.default.createDirectory(
                at: configFile.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("[shell]\ncommand = [\"/bin/bash\", \"--noprofile\", \"--norc\"]\nintegration = \"none\"\n".utf8)
                .write(to: configFile)
        }
    }

    func connectServer() async throws -> ServerClient {
        try await ServerClient.connect(socketPath: serverPaths.socket.path, client: "e2e")
    }

    /// テストは実行ファイルを起動するだけでビルドはしないので、無ければ何をすべきかを書いて落とす
    static func executable() throws -> URL {
        if let override = ProcessInfo.processInfo.environment["HUI_E2E_BINARY"] {
            return URL(fileURLWithPath: override)
        }
        return try builtExecutable(named: "hui")
    }

    private static var packageRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private var environment: [String: String] {
        var environment = ProcessInfo.processInfo.environment
        environment[ConfigPaths.testRootVariable] = root.path
        let resources = Self.packageRoot.appending(path: "vendor/ghostty-resources/ghostty")
        if environment["GHOSTTY_RESOURCES_DIR"] == nil,
            FileManager.default.fileExists(atPath: resources.path)
        {
            environment["GHOSTTY_RESOURCES_DIR"] = resources.path
        }
        return environment
    }

    func launch() async throws {
        let executable = try Self.executable()
        FileManager.default.createFile(atPath: appStderr.path, contents: nil)
        app = nil
        appExited = nil
        jobLabel = nil
        jobPID = nil
        do {
            let job = try await E2ELaunchd.start(
                executable: executable, environment: environment, standardError: appStderr, directory: root)
            self.job = job
            jobLabel = job.label
            jobPID = job.pid
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            // hui のペインの中で直接起動すると、hui の終了時に本物の huid ごと止められる恐れがあるので落とさない
            if ProcessInfo.processInfo.environment["HUI_PANE"] != nil {
                throw E2EError(
                    "hui could not be started as a launchd job: \(error). Starting it directly from inside a hui pane would put it in the session server's coalition, and macOS may terminate your real sessions when it quits. Check the hui items in System Settings > General > Login Items & Extensions (Allow in the Background) and run again."
                )
            }
            FileHandle.standardError.write(
                Data("e2e: launchd job unavailable, launching hui directly: \(error)\n".utf8))
            // launchd 側の試行が stderr に書いたものを持ち越さない
            FileManager.default.createFile(atPath: appStderr.path, contents: nil)
            try launchDirectly(executable)
        }
    }

    private func launchDirectly(_ executable: URL) throws {
        let process = Process()
        process.executableURL = executable
        process.environment = environment
        let stderrHandle = try FileHandle(forWritingTo: appStderr)
        // 子には複製した fd が渡るので、こちらの分は起動後に閉じて漏らさない
        defer { try? stderrHandle.close() }
        process.standardError = stderrHandle
        process.standardOutput = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        // waitUntilExit は呼んだスレッドの run loop を回して終了の通知を待つ。async のテストは await の後に
        // 別の協調スレッドで再開するので、通知が届かず子が終わっていても返らないことがあった。
        // 終了は dispatch のキューで呼ばれる terminationHandler で受け、期限つきで待つ
        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }
        try process.run()
        appExited = exited
        app = process
    }

    func waitUntilWindowAppears() async throws {
        let target = pid
        try await waitUntil(seconds: 20, "window owned by hui") {
            let windows = (CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]]) ?? []
            return windows.contains { ($0[kCGWindowOwnerPID as String] as? pid_t) == target }
        }
    }

    func terminateGracefully() async throws -> Int32 {
        if let job {
            Darwin.kill(job.pid, SIGTERM)
            if !Self.waitForExit(of: job.pid, seconds: 10) {
                Darwin.kill(job.pid, SIGKILL)
                _ = Self.waitForExit(of: job.pid, seconds: 5)
                removeJob()
                throw E2EError("hui did not exit after SIGTERM\napp stderr:\n\(stderrText)")
            }
            let code = await E2ELaunchd.lastExitCode(of: job)
            removeJob()
            guard let code else { throw E2EError("could not read hui's exit code from launchd\n\(stderrText)") }
            return code
        }
        guard let app, let appExited else { throw E2EError("hui is not running") }
        app.terminate()
        if !Self.waitForExit(appExited, seconds: 10) {
            Darwin.kill(app.processIdentifier, SIGKILL)
            _ = Self.waitForExit(appExited, seconds: 5)
            throw E2EError("hui did not exit after SIGTERM\napp stderr:\n\(stderrText)")
        }
        return app.terminationStatus
    }

    func cleanUp() {
        if let job {
            if Self.isAlive(job.pid) {
                Darwin.kill(job.pid, SIGKILL)
                _ = Self.waitForExit(of: job.pid, seconds: 5)
            }
            removeJob()
        }
        if let app, let appExited {
            if app.isRunning {
                Darwin.kill(app.processIdentifier, SIGKILL)
                _ = Self.waitForExit(appExited, seconds: 5)
            }
            self.app = nil
            self.appExited = nil
        }
        // huid は hui の終了後も残るので、ここで止めてから作業ディレクトリを消す
        let socket = serverPaths.socket
        let done = DispatchSemaphore(value: 0)
        Task.detached {
            await ServerClient.shutdownIfRunning(socketPath: socket.path)
            done.signal()
        }
        done.wait()
        let deadline = Date().addingTimeInterval(2)
        while FileManager.default.fileExists(atPath: socket.path) && Date() < deadline {
            usleep(50_000)
        }
        try? FileManager.default.removeItem(at: root)
    }

    private func removeJob() {
        guard let job else { return }
        E2ELaunchd.remove(job)
        self.job = nil
    }

    private static func isAlive(_ pid: pid_t) -> Bool {
        !(Darwin.kill(pid, 0) == -1 && errno == ESRCH)
    }

    /// launchd 経由の hui は子ではないので終了の通知が来ない。pid が消えるのを見て待つ
    private static func waitForExit(of pid: pid_t, seconds: Double) -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while isAlive(pid) {
            if Date() >= deadline { return false }
            usleep(50_000)
        }
        return true
    }

    // DispatchSemaphore.wait は async の文脈から呼べない(Swift 6 ではエラー)ので、同期の関数に閉じ込める
    private static func waitForExit(_ exited: DispatchSemaphore, seconds: Double) -> Bool {
        exited.wait(timeout: .now() + seconds) == .success
    }

    /// hui の子孫のうち hui-attach の pid。libghostty は login と bash -c "exec -l ..." を挟むので直接の子とは限らない
    func attachRelayPIDs() throws -> [pid_t] {
        let ps = Process()
        ps.executableURL = URL(fileURLWithPath: "/bin/ps")
        ps.arguments = ["-A", "-o", "pid=,ppid=,comm="]
        let pipe = Pipe()
        ps.standardOutput = pipe
        ps.standardError = FileHandle.nullDevice
        let exited = DispatchSemaphore(value: 0)
        ps.terminationHandler = { _ in exited.signal() }
        try ps.run()
        let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        _ = Self.waitForExit(exited, seconds: 5)

        var parent: [pid_t: pid_t] = [:]
        var name: [pid_t: String] = [:]
        for line in output.split(separator: "\n") {
            let fields = line.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true)
            guard fields.count == 3, let child = pid_t(fields[0]), let ppid = pid_t(fields[1]) else { continue }
            parent[child] = ppid
            // exec -l で argv[0] が "-hui-attach" になることがある
            var command = String(fields[2]).trimmingCharacters(in: .whitespaces)
            command = (command as NSString).lastPathComponent
            if command.hasPrefix("-") { command.removeFirst() }
            name[child] = command
        }
        let root = pid
        return name.compactMap { candidate, command -> pid_t? in
            guard command == "hui-attach" else { return nil }
            var current = parent[candidate]
            var hops = 0
            while let p = current, p > 1, hops < 32 {
                if p == root { return candidate }
                current = parent[p]
                hops += 1
            }
            return nil
        }
    }

    var stderrText: String {
        (try? String(contentsOf: appStderr, encoding: .utf8)) ?? ""
    }

    func waitUntil(seconds: Double = 10, _ description: String, _ condition: () async throws -> Bool) async throws {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if try await condition() { return }
            try await Task.sleep(for: .milliseconds(100))
        }
        throw E2EError("timed out waiting for \(description)\napp stderr:\n\(stderrText)")
    }
}

struct E2EError: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}
