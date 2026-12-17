import Foundation
import HuiServer

#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// ペインのシェルを起こす。分離するときは、ペインごとのジョブの中の stub(`huid --pane-stub`)に起こさせる
final class PaneLauncher {
    private let isolation: PaneIsolation
    private let paths: ServerPaths
    private let helper: URL
    private let stub: URL
    private let pidTimeout: Duration
    private let log: (String) -> Void
    /// launchd が応えなかったら、この huid のあいだは試さない。待つあいだ huid のループが止まるのを毎ペイン繰り返さないため
    private var jobsDisabled = false
    /// SSH 越しに起きた huid からは、ログインしているユーザーの gui ドメインに届くとは限らない
    private let startedOverSSH: Bool

    init(
        isolation: PaneIsolation, paths: ServerPaths, helper: URL, stub: URL, pidTimeout: Duration,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        log: @escaping (String) -> Void = HuiServer.log
    ) {
        self.isolation = isolation
        self.paths = paths
        self.helper = helper
        self.stub = stub
        self.pidTimeout = pidTimeout
        self.log = log
        startedOverSSH = environment["SSH_CONNECTION"] != nil
    }

    private func disableJobs(reason: String) {
        jobsDisabled = true
        log(
            "pane isolation unavailable (\(reason)); panes now start directly and share huid's coalition until huid restarts"
        )
    }

    func start(id: UUID, cwd: String, command: ShellCommand, cols: UInt16, rows: UInt16, home: String) throws
        -> PaneHost
    {
        // lock を取れずに終わる huid に打ち切りのログを残さないよう、最初のペインまで待つ
        if case .jobs = isolation, startedOverSSH, !jobsDisabled { disableJobs(reason: "started over SSH") }
        guard case .jobs(let jobs) = isolation, !jobsDisabled else {
            return try PaneHost(id: id, cwd: cwd, command: command, cols: cols, rows: rows, home: home, helper: helper)
        }
        return try startIsolated(jobs: jobs, id: id, cwd: cwd, command: command, cols: cols, rows: rows, home: home)
    }

    private enum IsolationFailure: Error {
        /// launchd 側が応えない。以後のペインでも同じことになる
        case unresponsive(String)
        /// stub がこのペインについて書いてきた理由
        case pane(String)
    }

    private func startIsolated(
        jobs: PaneJobs, id: UUID, cwd: String, command: ShellCommand, cols: UInt16, rows: UInt16, home: String
    ) throws -> PaneHost {
        let terminal = try PaneHost.openTerminal(cwd: cwd, home: home, cols: cols, rows: rows)
        // stub が slave を開くより先にこちらが閉じると、XNU が winsize を 0 に戻してしまう
        defer { _ = close(terminal.slave) }
        do {
            return try isolatedHost(jobs: jobs, id: id, command: command, terminal: terminal)
        } catch .unresponsive(let reason) {
            disableJobs(reason: reason)
        } catch .pane(let reason) {
            log("could not isolate pane \(id.uuidString) (\(reason)); starting it directly in huid's coalition")
        }
        return try PaneHost(id: id, command: command, terminal: terminal, helper: helper)
    }

    /// 失敗したときは、直接 spawn に落とせるよう作りかけのディレクトリとジョブを片付けてから投げる
    private func isolatedHost(jobs: PaneJobs, id: UUID, command: ShellCommand, terminal: PaneHost.Terminal)
        throws(IsolationFailure) -> PaneHost
    {
        let directory: PaneDirectory
        do {
            directory = try PaneDirectory.create(in: paths, pane: id)
        } catch {
            throw .pane("could not create the pane directory: \(error)")
        }
        do {
            try directory.writeSpec(
                PaneSpec(
                    tty: terminal.slavePath, cwd: terminal.cwd, path: command.path, argv: command.argv,
                    env: PaneHost.environment(of: command, cwd: terminal.cwd)))
        } catch {
            directory.remove()
            throw .pane("could not write the pane spec: \(error)")
        }
        let label = label()
        do throws(IsolationFailure) {
            do {
                try jobs.bootstrap(label, [stub.path, "--pane-stub", directory.url.path])
            } catch {
                throw IsolationFailure.unresponsive("could not bootstrap the pane job: \(error)")
            }
            let pids = try waitForPIDsOfLateStub(in: directory)
            return PaneHost(
                id: id, cwd: terminal.cwd, masterFD: terminal.master, pid: pids.shell, stubPID: pids.stub,
                directory: directory, label: label, jobs: jobs)
        } catch {
            abandon(jobs: jobs, label: label, directory: directory)
            throw error
        }
    }

    /// 直接 spawn に落とす前に、stub が遅れてシェルを起こさないようにし、トークンを含む spec をディレクトリごと消す
    private func abandon(jobs: PaneJobs, label: String, directory: PaneDirectory) {
        directory.removeSpec()
        try? jobs.remove(label)
        directory.remove()
    }

    /// 上限までに pid が無くても、stub がすでに spec を持っていっていれば launchd は動いていて stub が遅れているだけ。
    /// ここで打ち切ると、多数のペインを続けて開き直すときに 1 つの遅れで残りすべてが分離されなくなるので、もう 1 回だけ待つ
    private func waitForPIDsOfLateStub(in directory: PaneDirectory) throws(IsolationFailure) -> (
        shell: pid_t, stub: pid_t
    ) {
        do {
            return try waitForPIDs(in: directory)
        } catch IsolationFailure.unresponsive(let reason) {
            guard !directory.removeSpec() else { throw IsolationFailure.unresponsive(reason) }
            do {
                return try waitForPIDs(in: directory)
            } catch IsolationFailure.unresponsive {
                throw IsolationFailure.unresponsive(
                    "the pane stub took the spec but wrote no pid within \(pidTimeout * 2)")
            }
        }
    }

    /// 前の huid が片付けずに死んだときの残り物を消す。lock を取った後、ペインを起こす前に呼ぶ。起動は止めない
    func removeLeftovers() {
        if case .jobs(let jobs) = isolation {
            let prefix = labelPrefix()
            do {
                for (label, stub) in LaunchdJob.runningPIDs(in: try jobs.list(), prefix: prefix) {
                    // 持ち主の huid が生きているジョブは、まだそのペインのもの
                    guard let owner = LaunchdJob.pid(ofLabel: label, prefix: prefix),
                        kill(owner, 0) != 0, errno == ESRCH
                    else { continue }
                    do { try jobs.remove(label, runningStub: stub) } catch {
                        log("could not remove leftover pane job \(label): \(error)")
                    }
                }
            } catch {
                log("could not list leftover pane jobs: \(error)")
            }
        }
        // lock があるので、今ある panes/ の中身はすべて前の huid のもの。前の huid が分離していたかは分からない
        let root = PaneDirectory.root(in: paths)
        guard FileManager.default.fileExists(atPath: root.path) else { return }
        do { try FileManager.default.removeItem(at: root) } catch {
            log("could not remove leftover pane directories: \(error)")
        }
    }

    /// 終わる前に呼ぶ。自分のペインのディレクトリが残っていなければ panes/ も消す
    func removeEmptyPaneRoot() {
        _ = rmdir(PaneDirectory.root(in: paths).path)
    }

    private func waitForPIDs(in directory: PaneDirectory) throws(IsolationFailure) -> (shell: pid_t, stub: pid_t) {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: pidTimeout)
        while true {
            if let pids = directory.readPIDs() { return pids }
            if let message = directory.readError() { throw IsolationFailure.pane(message) }
            guard clock.now < deadline else {
                throw IsolationFailure.unresponsive("no pid from the pane stub within \(pidTimeout)")
            }
            usleep(5_000)
        }
    }

    private func label() -> String {
        LaunchdJob.paneLabel(
            stateHash: LaunchdJob.stateHash(of: paths.directory), pid: getpid(), nanos: WallClock.nanoseconds())
    }

    private func labelPrefix() -> String {
        LaunchdJob.panePrefix(stateHash: LaunchdJob.stateHash(of: paths.directory))
    }
}
