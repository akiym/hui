import Foundation
import Testing

@testable import HuiDaemon
@testable import HuiServer

#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

@Test func connectOrSpawnStartsDaemonAndLogs() async throws {
    let root = try shortTemporaryDirectory()
    let paths = ServerPaths(directory: root.appendingPathComponent("state"))
    let huid = builtExecutable("huid")
    var spawnedPID: pid_t?
    do {
        let client = try await DaemonLauncher.connectOrSpawn(executable: huid, paths: paths, client: "test")
        spawnedPID = client.serverPID
        #expect(client.serverPID != getpid())
        #expect(try await client.list().isEmpty)
        let again = try await DaemonLauncher.connectOrSpawn(executable: huid, paths: paths, client: "test")
        #expect(again.serverPID == client.serverPID)
        again.close()
        try await client.shutdown()
        try await reapDaemon(client.serverPID)
        #expect(FileManager.default.fileExists(atPath: paths.log.path))
    } catch {
        // root を消す前に、socket が残っているうちに止める
        await ServerClient.shutdownIfRunning(socketPath: paths.socket.path)
        if let spawnedPID { try? await reapDaemon(spawnedPID) }
        try? FileManager.default.removeItem(at: root)
        throw error
    }
    try? FileManager.default.removeItem(at: root)
}

private func reapDaemon(_ pid: pid_t) async throws {
    try await waitUntil("huid exits") { daemonExited(pid) }
}

@Test func connectOrSpawnGivesUpWhenExecutableCannotServe() async throws {
    let root = try shortTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let paths = ServerPaths(directory: root.appendingPathComponent("state"))
    await #expect(throws: (any Error).self) {
        try await DaemonLauncher.connectOrSpawn(
            executable: URL(fileURLWithPath: "/usr/bin/true"), paths: paths, client: "test",
            timeout: .milliseconds(300), launchdTimeout: .milliseconds(300))
    }
}

@Test func spawnedDaemonExitsOnSIGTERM() async throws {
    let root = try shortTemporaryDirectory()
    let paths = ServerPaths(directory: root.appendingPathComponent("state"))
    var spawnedPID: pid_t?
    do {
        // 繋いだままにしておく。切ると idle で終わってしまい、SIGTERM で終わったのか区別できない
        let client = try await DaemonLauncher.connectOrSpawn(
            executable: builtExecutable("huid"), paths: paths, client: "test")
        defer { client.close() }
        let pid = client.serverPID
        spawnedPID = pid
        #if os(Linux)
        let status = try String(contentsOfFile: "/proc/\(pid)/status", encoding: .utf8)
        let blocked = status.split(separator: "\n").first { $0.hasPrefix("SigBlk:") }
        #expect(blocked.map { $0.split(separator: "\t").last.map { UInt64($0, radix: 16) } } == 0)
        #endif
        #expect(kill(pid, SIGTERM) == 0)
        try await waitUntil(seconds: 3, "huid exits on SIGTERM") { daemonExited(pid) }
    } catch {
        await ServerClient.shutdownIfRunning(socketPath: paths.socket.path)
        if let spawnedPID { try? await reapDaemon(spawnedPID) }
        try? FileManager.default.removeItem(at: root)
        throw error
    }
    try? FileManager.default.removeItem(at: root)
}

@Test func shutdownSubcommandStopsDaemon() async throws {
    let root = try shortTemporaryDirectory()
    let paths = ServerPaths(directory: root.appendingPathComponent("state"))
    var spawnedPID: pid_t?
    do {
        let client = try await DaemonLauncher.connectOrSpawn(
            executable: builtExecutable("huid"), paths: paths, client: "test")
        defer { client.close() }
        spawnedPID = client.serverPID

        let process = Process()
        process.executableURL = builtExecutable("huid")
        process.arguments = ["--shutdown", paths.directory.path]
        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }
        try process.run()
        // 止まったままなら失敗にする。待つのは同期の関数に閉じ込める(async の文脈から wait は呼べない)
        let returned = waitForProcess(exited, seconds: 8)
        #expect(returned, "huid --shutdown did not return")
        if !returned {
            // 止まった --shutdown は SIGTERM をブロックして継いでいることがあるので SIGKILL で片付ける
            kill(process.processIdentifier, SIGKILL)
            _ = waitForProcess(exited, seconds: 5)
        }
        #expect(process.terminationStatus == 0)
        try await waitUntil(seconds: 3, "huid exits") { daemonExited(client.serverPID) }
    } catch {
        await ServerClient.shutdownIfRunning(socketPath: paths.socket.path)
        if let spawnedPID { try? await reapDaemon(spawnedPID) }
        try? FileManager.default.removeItem(at: root)
        throw error
    }
    try? FileManager.default.removeItem(at: root)
}

private func waitForProcess(_ exited: DispatchSemaphore, seconds: Double) -> Bool {
    exited.wait(timeout: .now() + seconds) == .success
}

@Test func connectOrSpawnGivesUpOnServerThatNeverAnswers() async throws {
    let root = try shortTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let paths = ServerPaths(directory: root.appendingPathComponent("state"))
    try paths.ensureDirectory()
    let fd = try listeningSocket(at: paths.socket.path)
    defer { UnixSocket.closeFD(fd) }
    let started = ContinuousClock.now
    // 応えない huid が lock を持っているなら起動し直しても無駄なので、待ちは 1 回で諦める
    await #expect(throws: ServerClientError.timeout) {
        try await DaemonLauncher.connectOrSpawn(
            executable: URL(fileURLWithPath: "/usr/bin/false"), paths: paths, client: "test")
    }
    #expect(ContinuousClock.now - started < .seconds(4))
}

/// 本番と同じく、制御端末を持たないセッションリーダーとして起動した huid の下でシェルが制御端末を持てているか。
/// テストのプロセスが直接 PaneHost を起こす経路では、この違いが出ない
@Test func spawnedDaemonGivesShellControllingTTY() async throws {
    let root = try shortTemporaryDirectory()
    let paths = ServerPaths(directory: root.appendingPathComponent("state"))
    var spawnedPID: pid_t?
    var harness: RelayHarness?
    do {
        let client = try await DaemonLauncher.connectOrSpawn(
            executable: builtExecutable("huid"), paths: paths, client: "test")
        defer { client.close() }
        spawnedPID = client.serverPID
        let pane = UUID()
        let relay = RelayHarness(
            socketPath: paths.socket.path,
            request: AttachRequest(
                pane: pane, cwd: "/tmp", env: ["PATH": "/usr/bin:/bin", "PS1": "$ "], command: ["/bin/sh"],
                shellIntegration: .none, cols: 80, rows: 24))
        harness = relay
        let shell = try await relay.waitForAttach().pid
        relay.type("echo ctty-$((1+1)) > /dev/tty\n")
        try await relay.waitForOutput("ctty-2")
        // helper の Swift ランタイムの診断は huid のログへ行き、画面には出ない
        #expect(!relay.text.contains("swift runtime"))
        relay.type("sleep 30\n")
        let deadline = ContinuousClock.now.advanced(by: .seconds(10))
        var foreground: pid_t = 0
        while foreground <= 0 || foreground == shell {
            guard ContinuousClock.now < deadline else {
                throw WaitTimeout(what: "sleep in the foreground (last \(foreground), shell \(shell))")
            }
            try await Task.sleep(for: .milliseconds(50))
            foreground = try await client.foregroundPID(of: pane)
        }
        try await client.kill(pane)
        _ = try await relay.waitForExit()
        try await client.shutdown()
        try await reapDaemon(client.serverPID)
    } catch {
        await ServerClient.shutdownIfRunning(socketPath: paths.socket.path)
        if let spawnedPID { try? await reapDaemon(spawnedPID) }
        await harness?.tearDown()
        try? FileManager.default.removeItem(at: root)
        throw error
    }
    await harness?.tearDown()
    try? FileManager.default.removeItem(at: root)
}

/// `--detach` は launchd のジョブが起こす起動役。本物の huid を別セッションに起こして自分は終わる
@Test func detachSubcommandStartsDaemonInItsOwnSessionAndExits() async throws {
    let root = try shortTemporaryDirectory()
    let paths = ServerPaths(directory: root.appendingPathComponent("state"))
    var client: ServerClient?
    do {
        let status = try runHuid(["--detach", "--state-dir", paths.directory.path])
        #expect(status == 0)
        let connected = try await connectWithRetry(paths: paths)
        client = connected
        #expect(getsid(connected.serverPID) == connected.serverPID)
        #expect(connected.serverPID != getpid())
        // 動いているところでもう一度起動役が走っても、本物は alreadyRunning で終わり、動いている方は残る
        #expect(try runHuid(["--detach", "--state-dir", paths.directory.path]) == 0)
        let again = try await ServerClient.connect(socketPath: paths.socket.path, client: "test")
        #expect(again.serverPID == connected.serverPID)
        again.close()
        try await connected.shutdown()
        try await waitUntil("huid exits") { daemonExited(connected.serverPID) }
    } catch {
        await ServerClient.shutdownIfRunning(socketPath: paths.socket.path)
        client?.close()
        try? FileManager.default.removeItem(at: root)
        throw error
    }
    try? FileManager.default.removeItem(at: root)
}

@Test func detachRequiresStateDirAndRejectsShutdown() throws {
    #expect(try runHuid(["--detach"]) == 2)
    #expect(try runHuid(["--detach", "--shutdown", "/tmp/nowhere"]) == 2)
    #expect(try runHuid(["--shutdown", "/tmp/nowhere", "--detach"]) == 2)
}

/// huid を引数付きで起こして終了コードを返す。stdout / stderr は捨てる。
/// Linux の Process は --detach が起こした孫の終了まで waitUntilExit から返らないので、posix_spawn で起こす
private func runHuid(_ arguments: [String]) throws -> Int32 {
    #if canImport(Darwin)
    var actions: posix_spawn_file_actions_t?
    #else
    var actions = posix_spawn_file_actions_t()
    #endif
    posix_spawn_file_actions_init(&actions)
    defer { posix_spawn_file_actions_destroy(&actions) }
    posix_spawn_file_actions_addopen(&actions, 1, "/dev/null", O_WRONLY, 0)
    posix_spawn_file_actions_addopen(&actions, 2, "/dev/null", O_WRONLY, 0)
    let executable = builtExecutable("huid").path
    let cArgv = (["huid"] + arguments).map { strdup($0) } + [nil]
    let cEnv = ProcessInfo.processInfo.environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
    defer {
        for arg in cArgv { free(arg) }
        for entry in cEnv { free(entry) }
    }
    var pid: pid_t = 0
    let rc = posix_spawn(&pid, executable, &actions, nil, cArgv, cEnv)
    guard rc == 0 else { throw DaemonLauncherError.spawn(rc) }
    var status: Int32 = 0
    while waitpid(pid, &status, 0) == -1 {
        guard errno == EINTR else { throw DaemonLauncherError.spawn(errno) }
    }
    // WIFEXITED / WEXITSTATUS は Swift では使えないマクロ
    return (status & 0x7f) == 0 ? (status >> 8) & 0xff : -1
}

/// 起動役は本物が bind する前に終わるので、繋がるまで待つ
private func connectWithRetry(paths: ServerPaths, seconds: Double = 5) async throws -> ServerClient {
    let deadline = Date().addingTimeInterval(seconds)
    while true {
        do { return try await ServerClient.connect(socketPath: paths.socket.path, client: "test") } catch {
            guard Date() < deadline else { throw error }
        }
        try await Task.sleep(for: .milliseconds(100))
    }
}

/// 子なら waitpid で回収し、子でなければ(launchd 経由で起きた huid)kill(pid, 0) の ESRCH で終了を見る
func daemonExited(_ pid: pid_t) -> Bool {
    let r = waitpid(pid, nil, WNOHANG)
    if r == pid { return true }
    if r == -1 && errno == ECHILD { return (kill(pid, 0) == -1 && errno == ESRCH) || isZombie(pid) }
    return false
}

/// GitHub Actions のコンテナは PID 1 が tail -f /dev/null で孤児を回収しないので、終わった huid はゾンビのまま残り
/// kill(pid, 0) が成功し続ける。macOS では launchd が回収するので見なくてよい
private func isZombie(_ pid: pid_t) -> Bool {
    #if os(Linux)
    // comm に ")" や空白が入りうるので、最後の ")" の後ろの状態の 1 文字を見る
    guard let stat = try? String(contentsOfFile: "/proc/\(pid)/stat", encoding: .utf8),
        let close = stat.lastIndex(of: ")")
    else { return false }
    return stat[close...].dropFirst().drop { $0 == " " }.first == "Z"
    #else
    return false
    #endif
}

@Test func appendToLogWritesTimestampedLine() throws {
    let root = try shortTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let paths = ServerPaths(directory: root.appendingPathComponent("state"))
    DaemonLauncher.appendToLog("hui: first", paths: paths)
    DaemonLauncher.appendToLog("hui: second", paths: paths)
    let log = try String(contentsOf: paths.log, encoding: .utf8)
    let lines = log.split(separator: "\n")
    #expect(lines.count == 2)
    #expect(lines[0].hasSuffix(" hui: first"))
    #expect(lines[1].hasSuffix(" hui: second"))
    #expect(lines[0].split(separator: " ").first?.count == 20)  // ISO 8601 の時刻 "2026-11-03T10:00:00Z"
}

@Test func concurrentConnectOrSpawnSharesOneDaemon() async throws {
    let root = try shortTemporaryDirectory()
    let paths = ServerPaths(directory: root.appendingPathComponent("state"))
    let huid = builtExecutable("huid")
    do {
        async let a = DaemonLauncher.connectOrSpawn(executable: huid, paths: paths, client: "test-a")
        async let b = DaemonLauncher.connectOrSpawn(executable: huid, paths: paths, client: "test-b")
        let (first, second) = try await (a, b)
        #expect(first.serverPID == second.serverPID)
        second.close()
        try await first.shutdown()
        try await waitUntil("huid exits") { daemonExited(first.serverPID) }
    } catch {
        await ServerClient.shutdownIfRunning(socketPath: paths.socket.path)
        try? FileManager.default.removeItem(at: root)
        throw error
    }
    try? FileManager.default.removeItem(at: root)
}

@Test func launchdFailurePrefixIsStable() {
    #expect(
        DaemonLauncher.launchdFailurePrefix
            == "hui: launchd startup failed; starting huid directly (it may end with hui): ")
}

#if os(macOS)
/// gui ドメインがある Mac では launchd 経路を通る。通ったときはジョブが残らず、huid は子ではない。
/// CI のように通れない環境では直接経路に落ちてログにその旨が残る
@Test func launchdPathLeavesNoJobAndNoChild() async throws {
    let root = try shortTemporaryDirectory()
    let paths = ServerPaths(directory: root.appendingPathComponent("state"))
    do {
        let client = try await DaemonLauncher.connectOrSpawn(
            executable: builtExecutable("huid"), paths: paths, client: "test")
        let log = try String(contentsOf: paths.log, encoding: .utf8)
        let prefix = LaunchdJob.prefix(stateHash: LaunchdJob.stateHash(of: paths.directory))
        if log.contains(DaemonLauncher.launchdFailurePrefix) {
            #expect(waitpid(client.serverPID, nil, WNOHANG) == 0)  // 直接経路: 子
        } else {
            let reaped = waitpid(client.serverPID, nil, WNOHANG)
            let reapError = errno
            #expect(reaped == -1 && reapError == ECHILD)
            let list = try Launchctl.run(["list"])
            #expect(!list.contains(prefix))
            // bootout の SIGTERM は非同期に届く(届くなら)ので、少し待ってから生存を確かめる
            try await Task.sleep(for: .seconds(1))
            #expect(kill(client.serverPID, 0) == 0)
            #expect(try await client.list().isEmpty)
            #expect(getsid(client.serverPID) == client.serverPID)
        }
        try await client.shutdown()
        try await waitUntil("huid exits") { daemonExited(client.serverPID) }
    } catch {
        await ServerClient.shutdownIfRunning(socketPath: paths.socket.path)
        try? FileManager.default.removeItem(at: root)
        throw error
    }
    try? FileManager.default.removeItem(at: root)
}

@Test func launcherThatCannotStartFallsBackToDirect() async throws {
    let root = try shortTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let paths = ServerPaths(directory: root.appendingPathComponent("state"))
    await #expect(throws: (any Error).self) {
        try await DaemonLauncher.connectOrSpawn(
            executable: URL(fileURLWithPath: "/usr/bin/true"), paths: paths, client: "test",
            timeout: .milliseconds(300), launchdTimeout: .milliseconds(500))
    }
    let log = (try? String(contentsOf: paths.log, encoding: .utf8)) ?? ""
    #expect(log.contains(DaemonLauncher.launchdFailurePrefix))
    let prefix = LaunchdJob.prefix(stateHash: LaunchdJob.stateHash(of: paths.directory))
    #expect(!(try Launchctl.run(["list"])).contains(prefix))
}
#endif
