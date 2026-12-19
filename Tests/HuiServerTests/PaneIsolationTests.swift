import Foundation
import Testing

@testable import HuiDaemon
@testable import HuiServer

#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

private func withIsolatedRelays(
    isolated: Bool = true,
    jobs: PaneJobs? = nil,
    paneStub: URL? = nil,
    panePIDTimeout: Duration = .seconds(1),
    _ body: (Relays, ServerClient, ServerPaths) async throws -> Void
) async throws {
    let jobs = jobs ?? directPaneJobs().jobs
    try await withRelays(
        paneIsolation: isolated ? .jobs(jobs) : .none, paneStub: paneStub, panePIDTimeout: panePIDTimeout
    ) { relays, client in
        try await body(relays, client, relays.paths)
    }
}

private func request(_ pane: UUID, command: [String] = ["/bin/sh"], cols: UInt16 = 80, rows: UInt16 = 24)
    -> AttachRequest
{
    AttachRequest(
        pane: pane, cwd: "/tmp", env: ["PATH": "/usr/bin:/bin", "PS1": "$ "], command: command,
        shellIntegration: .none, cols: cols, rows: rows)
}

private func paneDirectoryNames(_ paths: ServerPaths) -> [String] {
    (try? FileManager.default.contentsOfDirectory(atPath: PaneDirectory.root(in: paths).path)) ?? []
}

private func exitStatus(of pane: UUID, in exited: Box<[PaneExitedEvent]>) async throws -> HuiServer.ExitStatus? {
    try await waitUntil("paneExited for \(pane)") { exited.value.contains { $0.pane == pane } }
    return exited.value.first { $0.pane == pane }?.status
}

private let shortPIDTimeout: Duration = .milliseconds(200)
/// stub が応える(error を書く)はずのテスト用。書いたばかりのスクリプトの初回起動は macOS で 200 ms を超えることがある
private let responsivePIDTimeout: Duration = .seconds(5)
private let unavailableSuffix = "; panes now start directly and share huid's coalition until huid restarts"

private func failingPaneJobs(_ bootstraps: Box<Int>) -> PaneJobs {
    PaneJobs(
        bootstrap: { _, _ in
            bootstraps.value += 1
            throw POSIXError(.EPERM)
        },
        bootout: { _ in }, list: { "" })
}

private func countingPaneJobs(_ base: PaneJobs, _ bootstraps: Box<Int>, bootout: Bool = true) -> PaneJobs {
    PaneJobs(
        bootstrap: { label, arguments in
            bootstraps.value += 1
            try base.bootstrap(label, arguments)
        },
        bootout: { label in if bootout { try base.bootout(label) } }, list: base.list)
}

/// paneStub の代わりに起こさせるスクリプト。引数は本物の stub と同じ(`--pane-stub <dir>`)
private func withStubScript(_ body: String, _ run: (URL) async throws -> Void) async throws {
    let directory = try shortTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let script = directory.appendingPathComponent("stub")
    try Data("#!/bin/sh\n\(body)\n".utf8).write(to: script)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
    try await run(script)
}

/// Server を通さずに PaneLauncher で 2 つのペインを続けて起こし、出たログを返す
private func logsOfTwoPanes(
    isolation: PaneIsolation, stub: URL? = nil, pidTimeout: Duration = shortPIDTimeout,
    environment: [String: String] = [:],
    prepare: (ServerPaths) throws -> Void = { _ in }
) throws -> [String] {
    let root = try shortTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let lines = Box<[String]>([])
    let helper = builtExecutable("huid")
    let paths = ServerPaths(directory: root.appendingPathComponent("state"))
    try prepare(paths)
    let launcher = PaneLauncher(
        isolation: isolation, paths: paths, helper: helper,
        stub: stub ?? helper, pidTimeout: pidTimeout, environment: environment, log: { lines.value.append($0) })
    let command = ShellCommand(path: "/bin/sh", argv: ["/bin/sh"], env: ["PATH": "/usr/bin:/bin"])
    for _ in 0..<2 {
        let host = try launcher.start(id: UUID(), cwd: "/tmp", command: command, cols: 80, rows: 24, home: "/tmp")
        host.sendKill()
        while host.reap() == nil { usleep(5_000) }
        host.close()
    }
    return lines.value
}

/// launchd がすぐ stub を起こし、stub が spec を持っていった後で遅れた場合を作る。spec は bootstrap の中で持っていき、
/// delay の後に戻して本物の stub を起こす。本物の stub は起動してすぐ spec を取るので、遅れる位置をスクリプトでは作れない
private func lateAfterTakingSpecJobs(_ base: PaneJobs, _ bootstraps: Box<Int>, delaySeconds: Double) -> PaneJobs {
    PaneJobs(
        bootstrap: { label, arguments in
            bootstraps.value += 1
            let directory = PaneDirectory(url: URL(fileURLWithPath: try #require(arguments.last)))
            let spec = try #require(try directory.takeSpec())
            Thread {
                Thread.sleep(forTimeInterval: delaySeconds)
                do {
                    try directory.writeSpec(spec)
                    try base.bootstrap(label, arguments)
                } catch {
                    Issue.record("could not start the late stub: \(error)")
                }
            }.start()
        },
        bootout: base.bootout, list: base.list)
}

/// シェルに自分の端末を答えさせる
private func ttyOf(_ relay: RelayHarness) async throws -> String {
    relay.type("echo tty-$(tty)-end-$((1+1))\n")
    try await relay.waitForOutput("-end-2")
    let match = try #require(relay.text.firstMatch(of: /tty-(\/dev\/[^\s]+)-end-2/))
    return String(match.1)
}

/// その端末を制御端末に持つプロセス
private func processes(onTTY tty: String) throws -> [pid_t] {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/bin/ps")
    process.arguments = ["-t", tty, "-o", "pid="]
    let pipe = Pipe()
    process.standardOutput = pipe
    try process.run()
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return String(decoding: data, as: UTF8.self).split(whereSeparator: \.isWhitespace).compactMap { pid_t($0) }
}

/// 親のいなくなったプロセスは、回収されるまで kill(pid, 0) が通る。Linux のコンテナの init は回収しないことがある
private func processIsGone(_ pid: pid_t) -> Bool {
    if kill(pid, 0) != 0 { return true }
    #if os(Linux)
    guard let stat = try? String(contentsOfFile: "/proc/\(pid)/stat", encoding: .utf8),
        let end = stat.lastIndex(of: ")")
    else { return true }
    return stat[stat.index(after: end)...].trimmingCharacters(in: .whitespaces).hasPrefix("Z")
    #else
    return false
    #endif
}

/// 前の huid が残したペインのディレクトリ。stub に渡す前の spec も残っている
private func placeLeftoverDirectory(in paths: ServerPaths) throws {
    let leftover = PaneDirectory.root(in: paths).appendingPathComponent("\(UUID().uuidString).1")
    try FileManager.default.createDirectory(at: leftover, withIntermediateDirectories: true)
    try Data("{}".utf8).write(to: leftover.appendingPathComponent("spec.json"))
}

/// 分離したペインを 2 つ開いてからサーバを stop で止め、ジョブと状態ディレクトリが残っていないことを確かめる
private func expectNoLeftoversAfterStopping(_ stop: (Server, ServerPaths) async throws -> Void) async throws {
    let direct = directPaneJobs()
    var relays: Relays?
    do {
        try await withTestServer(paneIsolation: .jobs(direct.jobs)) { paths, server, thread in
            let made = Relays(paths: paths)
            relays = made
            for _ in 0..<2 { _ = try await made.attach(UUID()).waitForAttach() }
            let labels = direct.labels
            #expect(labels.count == 2)
            try await stop(server, paths)
            try await waitUntil("server thread exits") { thread.isFinished }
            #expect(!FileManager.default.fileExists(atPath: PaneDirectory.root(in: paths).path))
            #expect(Set(direct.bootedOut) == Set(labels))
        }
    } catch {
        await relays?.tearDown()
        throw error
    }
    await relays?.tearDown()
}

@Suite(.serialized) struct PaneIsolationTests {
    @Test func isolatedPaneHasControllingTTYAndReportsShellPID() async throws {
        try await withIsolatedRelays { relays, _, _ in
            let relay = relays.attach(UUID())
            let reply = try await relay.waitForAttach()
            relay.type("echo ctty-$((1+1)) > /dev/tty; echo pid-$$-end-$((2+3))\n")
            // 打ち込んだ行の tty エコーには現れない文字列を待つ(エコーに一致すると出力の前に抜けてしまう)
            try await relay.waitForOutput("-end-5")
            #expect(relay.text.contains("ctty-2"))
            #expect(relay.text.contains("pid-\(reply.pid)-end-5"))
        }
    }

    @Test func isolatedPaneKeepsWindowSize() async throws {
        try await withIsolatedRelays { relays, _, _ in
            let relay = relays.attach(request(UUID(), cols: 101, rows: 33))
            _ = try await relay.waitForAttach()
            relay.type("echo size-$(stty size | tr ' ' x)-end-$((2+3))\n")
            try await relay.waitForOutput("-end-5")
            #expect(relay.text.contains("size-33x101-end-5"))
        }
    }

    @Test func isolatedPaneReportsExitCodeAndSignal() async throws {
        try await withIsolatedRelays { relays, client, _ in
            let exited = collectExits(on: client)
            let exiting = UUID()
            let first = relays.attach(exiting)
            _ = try await first.waitForAttach()
            first.type("exit 7\n")
            #expect(try await first.waitForExit() == 7)
            #expect(try await exitStatus(of: exiting, in: exited) == .exited(7))

            let killed = UUID()
            let second = relays.attach(killed)
            _ = try await second.waitForAttach()
            second.type("kill -KILL $$\n")
            #expect(try await exitStatus(of: killed, in: exited) == .signaled(SIGKILL))
        }
    }

    @Test func isolatedPaneEndsOnHangup() async throws {
        try await withIsolatedRelays { relays, client, _ in
            let exited = collectExits(on: client)
            let pane = UUID()
            let relay = relays.attach(pane)
            _ = try await relay.waitForAttach()
            relay.type("echo ready-$((2+3))\n")
            try await relay.waitForOutput("ready-5")
            try await client.kill(pane)
            #expect(try await relay.waitForExit() == 128 + SIGHUP)
            #expect(try await exitStatus(of: pane, in: exited) == .signaled(SIGHUP))
            #expect(try await client.list().isEmpty)
        }
    }

    @Test func shortLivedCommandStillAttachesAndReportsExit() async throws {
        try await withIsolatedRelays { relays, client, _ in
            let exited = collectExits(on: client)
            let pane = UUID()
            let relay = relays.attach(request(pane, command: ["/usr/bin/true"]))
            let reply = try await relay.waitForAttach()
            #expect(reply.pid > 0)
            #expect(try await relay.waitForExit() == 0)
            #expect(try await exitStatus(of: pane, in: exited) == .exited(0))
        }
    }

    @Test func reopeningSamePaneUsesAFreshDirectory() async throws {
        try await withIsolatedRelays { relays, client, paths in
            let exited = collectExits(on: client)
            let pane = UUID()
            let first = relays.attach(pane)
            _ = try await first.waitForAttach()
            let firstNames = Set(paneDirectoryNames(paths))
            #expect(firstNames.count == 1)
            first.type("exit 3\n")
            #expect(try await first.waitForExit() == 3)
            try await waitUntil("first paneExited") { !exited.value.isEmpty }
            #expect(exited.value.first?.status == .exited(3))

            let second = relays.attach(pane)
            _ = try await second.waitForAttach()
            let fresh = Set(paneDirectoryNames(paths)).subtracting(firstNames)
            #expect(fresh.count == 1)
            #expect(fresh.allSatisfy { $0.hasPrefix(pane.uuidString + ".") })
            second.type("exit 5\n")
            #expect(try await second.waitForExit() == 5)
            try await waitUntil("second paneExited") { exited.value.count == 2 }
            #expect(exited.value.last?.status == .exited(5))
        }
    }

    @Test func specIsGoneOnceThePaneIsAttached() async throws {
        try await withIsolatedRelays { relays, _, paths in
            let relay = relays.attach(UUID())
            _ = try await relay.waitForAttach()
            let names = paneDirectoryNames(paths)
            #expect(names.count == 1)
            for name in names {
                let files = try FileManager.default.contentsOfDirectory(
                    atPath: PaneDirectory.root(in: paths).appendingPathComponent(name).path)
                #expect(files.allSatisfy { !$0.hasPrefix("spec") && !$0.hasPrefix(".spec") })
                #expect(files.contains("pid"))
            }
        }
    }

    @Test func defaultServerStillSpawnsDirectly() async throws {
        try await withIsolatedRelays(isolated: false) { relays, _, paths in
            let relay = relays.attach(UUID())
            _ = try await relay.waitForAttach()
            relay.type("echo direct-$((3+4))\n")
            try await relay.waitForOutput("direct-7")
            #expect(!FileManager.default.fileExists(atPath: PaneDirectory.root(in: paths).path))
        }
    }

    @Test func bootstrapFailureFallsBackAndStopsTrying() async throws {
        let bootstraps = Box(0)
        try await withIsolatedRelays(jobs: failingPaneJobs(bootstraps), panePIDTimeout: shortPIDTimeout) {
            relays, _, paths in
            let first = relays.attach(UUID())
            _ = try await first.waitForAttach()
            first.type("echo fallback-$((1+1))\n")
            try await first.waitForOutput("fallback-2")
            #expect(paneDirectoryNames(paths).isEmpty)

            let second = relays.attach(UUID())
            _ = try await second.waitForAttach()
            #expect(bootstraps.value == 1)
        }

        let lines = try logsOfTwoPanes(isolation: .jobs(failingPaneJobs(Box(0))))
        #expect(lines.count == 1)
        #expect(lines.allSatisfy { $0.hasPrefix("pane isolation unavailable (") && $0.hasSuffix(unavailableSuffix) })
    }

    @Test func silentStubFallsBackWithinTimeoutAndStopsTrying() async throws {
        try await withStubScript("sleep 5") { stub in
            let bootstraps = Box(0)
            let jobs = countingPaneJobs(directPaneJobs().jobs, bootstraps)
            try await withIsolatedRelays(jobs: jobs, paneStub: stub, panePIDTimeout: shortPIDTimeout) {
                relays, _, paths in
                let clock = ContinuousClock()
                let started = clock.now
                let first = relays.attach(UUID())
                let reply = try await first.waitForAttach()
                #expect(clock.now - started < .seconds(1))
                #expect(try processes(onTTY: try await ttyOf(first)) == [reply.pid])
                #expect(paneDirectoryNames(paths).isEmpty)

                let second = relays.attach(UUID())
                _ = try await second.waitForAttach()
                #expect(bootstraps.value == 1)
            }

            let lines = try logsOfTwoPanes(isolation: .jobs(directPaneJobs().jobs), stub: stub)
            #expect(lines.count == 1)
            #expect(
                lines.allSatisfy { $0.hasPrefix("pane isolation unavailable (") && $0.hasSuffix(unavailableSuffix) })
        }
    }

    @Test func stubErrorFallsBackButKeepsTrying() async throws {
        try await withStubScript(#"echo boom > "$2/error"; exit 1"#) { stub in
            let bootstraps = Box(0)
            let jobs = countingPaneJobs(directPaneJobs().jobs, bootstraps)
            try await withIsolatedRelays(jobs: jobs, paneStub: stub, panePIDTimeout: responsivePIDTimeout) {
                relays, _, paths in
                let first = relays.attach(UUID())
                _ = try await first.waitForAttach()
                first.type("echo opened-$((2+2))\n")
                try await first.waitForOutput("opened-4")
                #expect(paneDirectoryNames(paths).isEmpty)

                let second = relays.attach(UUID())
                _ = try await second.waitForAttach()
                #expect(bootstraps.value == 2)
            }

            let lines = try logsOfTwoPanes(
                isolation: .jobs(directPaneJobs().jobs), stub: stub, pidTimeout: responsivePIDTimeout)
            #expect(lines.count == 2)
            #expect(
                lines.allSatisfy {
                    $0.hasPrefix("could not isolate pane ")
                        && $0.hasSuffix("; starting it directly in huid's coalition")
                })
        }
    }

    @Test func stubThatTookTheSpecButIsLateIsAdopted() async throws {
        let direct = directPaneJobs()
        let bootstraps = Box(0)
        // 1 回目の待ち(1 秒)は越え、2 回目の待ちが終わるまでには本物の stub が pid を書く
        let jobs = lateAfterTakingSpecJobs(direct.jobs, bootstraps, delaySeconds: 1.2)
        try await withIsolatedRelays(jobs: jobs, panePIDTimeout: .seconds(1)) { relays, _, paths in
            let relay = relays.attach(UUID())
            let reply = try await relay.waitForAttach()
            let names = paneDirectoryNames(paths)
            #expect(names.count == 1)
            let directory = PaneDirectory(
                url: PaneDirectory.root(in: paths).appendingPathComponent(try #require(names.first)))
            #expect(directory.readPIDs()?.shell == reply.pid)
            #expect(direct.bootedOut.isEmpty)
            #expect(try processes(onTTY: try await ttyOf(relay)) == [reply.pid])

            let second = relays.attach(UUID())
            _ = try await second.waitForAttach()
            #expect(bootstraps.value == 2)
        }
    }

    @Test func unwritablePaneRootFallsBackButKeepsTrying() throws {
        let bootstraps = Box(0)
        let jobs = countingPaneJobs(directPaneJobs().jobs, bootstraps)
        let lines = try logsOfTwoPanes(isolation: .jobs(jobs)) { paths in
            try paths.ensureDirectory()
            try Data().write(to: PaneDirectory.root(in: paths))
        }
        #expect(bootstraps.value == 0)
        #expect(lines.count == 2)
        #expect(
            lines.allSatisfy {
                $0.hasPrefix("could not isolate pane ") && $0.hasSuffix("; starting it directly in huid's coalition")
            })
    }

    @Test func sshSessionsSkipIsolation() throws {
        let bootstraps = Box(0)
        let jobs = countingPaneJobs(directPaneJobs().jobs, bootstraps)
        let lines = try logsOfTwoPanes(isolation: .jobs(jobs), environment: ["SSH_CONNECTION": "x"])
        #expect(bootstraps.value == 0)
        #expect(lines == ["pane isolation unavailable (started over SSH)" + unavailableSuffix])
    }

    @Test func lateStubDoesNotStartASecondShell() async throws {
        let huid = builtExecutable("huid")
        try await withStubScript("sleep 0.5; exec '\(huid.path)' \"$@\"") { stub in
            // launchd の bootout は SIGTERM を無視する stub をすぐには止めない。遅れた stub が生き残る場合を作る
            let jobs = countingPaneJobs(directPaneJobs().jobs, Box(0), bootout: false)
            try await withIsolatedRelays(jobs: jobs, paneStub: stub, panePIDTimeout: shortPIDTimeout) {
                relays, _, paths in
                let relay = relays.attach(UUID())
                let reply = try await relay.waitForAttach()
                let tty = try await ttyOf(relay)
                try await Task.sleep(for: .seconds(1))
                #expect(try processes(onTTY: tty) == [reply.pid])
                #expect(paneDirectoryNames(paths).isEmpty)
            }
        }
    }

    @Test func paneDirectoryAndJobAreRemovedWhenThePaneExits() async throws {
        let direct = directPaneJobs()
        try await withIsolatedRelays(jobs: direct.jobs) { relays, client, paths in
            let exited = collectExits(on: client)
            let pane = UUID()
            let relay = relays.attach(pane)
            _ = try await relay.waitForAttach()
            let labels = direct.labels
            #expect(labels.count == 1)
            relay.type("exit 4\n")
            #expect(try await exitStatus(of: pane, in: exited) == .exited(4))
            #expect(paneDirectoryNames(paths).isEmpty)
            #expect(direct.bootedOut == labels)
        }
    }

    @Test func killingOnlyTheStubEndsThePaneAsKilled() async throws {
        let direct = directPaneJobs()
        try await withIsolatedRelays(jobs: direct.jobs) { relays, client, _ in
            let exited = collectExits(on: client)
            let pane = UUID()
            let relay = relays.attach(request(pane, command: ["/bin/sleep", "30"]))
            let reply = try await relay.waitForAttach()
            let label = try #require(direct.labels.first)
            let stub = try #require(direct.stubPID(of: label))
            #expect(kill(stub, SIGKILL) == 0)
            #expect(try await exitStatus(of: pane, in: exited) == .signaled(SIGKILL))
            try await waitUntil("shell \(reply.pid) is gone") { processIsGone(reply.pid) }
        }
    }

    @Test func sigtermLeavesNoPaneDirectoriesOrJobs() async throws {
        try await expectNoLeftoversAfterStopping { server, _ in server.terminate() }
    }

    @Test func shutdownLeavesNoPaneDirectories() async throws {
        try await expectNoLeftoversAfterStopping { _, paths in
            await ServerClient.shutdownIfRunning(socketPath: paths.socket.path)
        }
    }

    @Test func startupRemovesLeftoverDirectoriesAndDeadOwnersJobs() async throws {
        let stub = Process()
        stub.executableURL = URL(fileURLWithPath: "/bin/sleep")
        stub.arguments = ["30"]
        try stub.run()
        defer { if stub.isRunning { kill(stub.processIdentifier, SIGKILL) } }
        let owner = Process()
        owner.executableURL = URL(fileURLWithPath: "/usr/bin/true")
        try owner.run()
        owner.waitUntilExit()
        let deadOwner = owner.processIdentifier

        let listing = Box("")
        let bootedOut = Box<[String]>([])
        let mine = Box("")
        let jobs = PaneJobs(
            bootstrap: { _, _ in throw POSIXError(.EPERM) }, bootout: { bootedOut.value.append($0) },
            list: { listing.value })
        let prepare = { (paths: ServerPaths) in
            try placeLeftoverDirectory(in: paths)
            let prefix = "com.akiym.hui.pane.\(LaunchdJob.stateHash(of: paths.directory))."
            mine.value = "\(prefix)\(deadOwner).1"
            listing.value =
                [
                    "PID\tStatus\tLabel",
                    "\(stub.processIdentifier)\t0\t\(mine.value)",
                    "-\t0\t\(prefix)\(getpid()).2",
                    "-\t0\tcom.akiym.hui.pane.0000000000000000.\(deadOwner).3",
                ].joined(separator: "\n") + "\n"
        }
        try await withTestServer(paneIsolation: .jobs(jobs), prepare: prepare) { paths, _, _ in
            #expect(paneDirectoryNames(paths).isEmpty)
            #expect(bootedOut.value == [mine.value])
            try await waitUntil("leftover stub is killed") { !stub.isRunning }
            #expect(stub.terminationReason == .uncaughtSignal)
            #expect(stub.terminationStatus == SIGKILL)
        }
    }

    @Test func leftoverCleanupFailureDoesNotStopStartup() async throws {
        let jobs = PaneJobs(
            bootstrap: { _, _ in throw POSIXError(.EPERM) }, bootout: { _ in throw POSIXError(.EIO) },
            list: { throw POSIXError(.EIO) })
        try await withTestServer(paneIsolation: .jobs(jobs), prepare: placeLeftoverDirectory) { paths, _, _ in
            let client = try await connect(paths)
            client.close()
            #expect(paneDirectoryNames(paths).isEmpty)
        }
    }
}
