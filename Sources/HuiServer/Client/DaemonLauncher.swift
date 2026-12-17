import Foundation

#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

public enum DaemonLauncherError: Error {
    case spawn(Int32)
}

#if canImport(Darwin)
package let spawnSetSID = Int16(POSIX_SPAWN_SETSID)
#else
// glibc は _GNU_SOURCE 下でしか定義せず、Swift の Glibc モジュールには出てこない
package let spawnSetSID: Int16 = 0x80
#endif

#if canImport(Darwin)
// hui が開いている CLOEXEC の付いていない fd(AppKit や libghostty のもの)を huid に漏らさない
package let spawnCloexecDefault = Int16(POSIX_SPAWN_CLOEXEC_DEFAULT)
#else
package let spawnCloexecDefault: Int16 = 0
#endif

public enum DaemonLauncher {
    static let retryInterval: Duration = .milliseconds(100)

    /// log() は fd 2 に書くので使えない。hui 側から huid.log に診断を残す。1 行を 1 回の write で書いて他の出力と混ざらないようにする
    public static func appendToLog(_ message: String, paths: ServerPaths) {
        try? paths.ensureDirectory()
        let fd = open(paths.log.path, O_WRONLY | O_CREAT | O_APPEND, 0o600)
        guard fd >= 0 else { return }
        defer { close(fd) }
        let bytes = Array("\(Date.now.formatted(.iso8601)) \(message)\n".utf8)
        var offset = 0
        while offset < bytes.count {
            let n = bytes.withUnsafeBytes { write(fd, $0.baseAddress! + offset, $0.count - offset) }
            if n > 0 { offset += n } else if n < 0 && errno == EINTR { continue } else { break }
        }
    }

    /// 親(hui)が終わっても生き残るよう、新しいセッションで起動する。huid の stderr は診断のためログに残す
    public static func spawn(executable: URL, paths: ServerPaths) throws -> pid_t {
        try paths.ensureDirectory()
        #if canImport(Darwin)
        var actions: posix_spawn_file_actions_t?
        var attr: posix_spawnattr_t?
        #else
        var actions = posix_spawn_file_actions_t()
        var attr = posix_spawnattr_t()
        #endif
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawnattr_init(&attr)
        defer { posix_spawnattr_destroy(&attr) }

        posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
        // 同時に起動した 2 つ目の huid が、動いている方のログを切り詰めないよう O_TRUNC は付けない
        posix_spawn_file_actions_addopen(&actions, 1, paths.log.path, O_WRONLY | O_CREAT | O_APPEND, 0o600)
        posix_spawn_file_actions_adddup2(&actions, 1, 2)
        // 呼び出し元は Swift concurrency の worker スレッドで、ほぼ全シグナルをブロックしている。
        // マスクは exec を越えて継がれるので、明示的に空にしないと huid が SIGTERM を受け取れない
        var empty = sigset_t()
        sigemptyset(&empty)
        var all = sigset_t()
        sigfillset(&all)
        posix_spawnattr_setsigmask(&attr, &empty)
        posix_spawnattr_setsigdefault(&attr, &all)
        posix_spawnattr_setflags(
            &attr, spawnSetSID | Int16(POSIX_SPAWN_SETSIGMASK) | Int16(POSIX_SPAWN_SETSIGDEF) | spawnCloexecDefault)

        let argv = ["huid", "--state-dir", paths.directory.path]
        let cArgv = argv.map { strdup($0) } + [nil]
        let cEnv = ProcessInfo.processInfo.environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer {
            for arg in cArgv { free(arg) }
            for entry in cEnv { free(entry) }
        }
        var pid: pid_t = 0
        let rc = posix_spawn(&pid, executable.path, &actions, &attr, cArgv, cEnv)
        guard rc == 0 else { throw DaemonLauncherError.spawn(rc) }
        return pid
    }

    static let launchdFailurePrefix = "hui: launchd startup failed; starting huid directly (it may end with hui): "

    /// protocolMismatch は古い huid が生きているということなので、起動し直さずそのまま投げる。
    /// timeout は huid が lock を持ったまま応えないということで、起動し直しても lock を取れないのでそのまま投げる
    public static func connectOrSpawn(
        executable: URL, paths: ServerPaths, client: String,
        timeout: Duration = .seconds(2),
        launchdTimeout: Duration = .seconds(5)
    ) async throws -> ServerClient {
        do {
            return try await ServerClient.connect(socketPath: paths.socket.path, client: client)
        } catch {
            if isFatal(error) { throw error }
        }

        #if os(macOS)
        // 直接 spawn した huid は hui の coalition に入り、hui の Force Quit で一緒に殺される。launchd に起こさせてそこから外す
        do {
            return try await connectViaLaunchd(
                executable: executable, paths: paths, client: client, timeout: launchdTimeout)
        } catch {
            if isFatal(error) { throw error }
            appendToLog(launchdFailurePrefix + String(describing: error), paths: paths)
        }
        #endif

        // 同時に別の huid が起動していても、後から来た方は alreadyRunning で exit 0 するだけなので、接続できない原因を問わず spawn してよい
        _ = try spawn(executable: executable, paths: paths)
        return try await waitForServer(paths: paths, client: client, timeout: timeout)
    }

    #if os(macOS)
    private static func connectViaLaunchd(
        executable: URL, paths: ServerPaths, client: String,
        timeout: Duration
    ) async throws -> ServerClient {
        try paths.ensureDirectory()
        let hash = LaunchdJob.stateHash(of: paths.directory)
        Launchctl.removeStale(paths: paths, stateHash: hash)
        let label = try Launchctl.bootstrap(executable: executable, paths: paths, stateHash: hash)
        do {
            let connected = try await waitForServer(paths: paths, client: client, timeout: timeout)
            // 本物の huid は起動役が別セッションに起こしていて launchd がジョブと一緒に片付けるプロセスグループの外にいるので、ジョブを外しても止まらない
            do { try Launchctl.bootout(label: label) } catch {
                appendToLog("hui: could not remove launchd job \(label): \(error)", paths: paths)
            }
            return connected
        } catch {
            try? Launchctl.bootout(label: label)
            throw error
        }
    }
    #endif

    private static func waitForServer(paths: ServerPaths, client: String, timeout: Duration) async throws
        -> ServerClient
    {
        let deadline = ContinuousClock.now.advanced(by: timeout)
        while true {
            try await Task.sleep(for: retryInterval)
            do {
                return try await ServerClient.connect(socketPath: paths.socket.path, client: client)
            } catch {
                if isFatal(error) || ContinuousClock.now >= deadline { throw error }
            }
        }
    }

    /// huid を起こし直しても待っても直らない失敗
    private static func isFatal(_ error: any Error) -> Bool {
        switch error as? ServerClientError {
        case .protocolMismatch, .timeout: true
        default: false
        }
    }
}
