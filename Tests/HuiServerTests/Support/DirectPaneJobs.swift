import Foundation

@testable import HuiDaemon

#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// launchd を通さず、bootstrap された arguments をテストのプロセスの子として直接起こす `PaneJobs`。
/// Foundation の Process で起こすので、テストのプロセスの fd は stub に継がれない
final class DirectPaneJobs: @unchecked Sendable {
    /// exited は DirectPaneJobs の lock の下でだけ読み書きする
    private final class Job: @unchecked Sendable {
        let label: String
        let process: Process
        #if os(Linux)
        var exited = false
        var isRunning: Bool { !exited }
        #else
        var isRunning: Bool { process.isRunning }
        #endif

        var pid: pid_t { process.processIdentifier }

        init(label: String, process: Process) {
            self.label = label
            self.process = process
        }
    }

    private let lock = NSLock()
    private var started: [Job] = []
    private var bootouts: [String] = []

    var jobs: PaneJobs {
        PaneJobs(
            bootstrap: { [self] label, arguments in try bootstrap(label: label, arguments: arguments) },
            bootout: { [self] label in bootout(label: label) },
            list: { [self] in list() })
    }

    var labels: [String] { lock.withLock { started.map(\.label) } }

    /// bootout された label を呼ばれた順に
    var bootedOut: [String] { lock.withLock { bootouts } }

    func stubPID(of label: String) -> pid_t? {
        lock.withLock { started.first { $0.label == label }?.pid }
    }

    private func bootstrap(label: String, arguments: [String]) throws {
        guard let executable = arguments.first else { throw POSIXError(.EINVAL) }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = Array(arguments.dropFirst())
        // launchd が渡す既定の環境の代わり。シェルには spec の環境だけが渡るので、ここに何があっても漏れない
        process.environment = ["PATH": "/usr/bin:/bin", "SWIFT_BACKTRACE": "enable=no"]
        try process.run()
        let job = Job(label: label, process: process)
        lock.withLock { started.append(job) }
        #if os(Linux)
        // launchd のように stub が消えたらすぐ回収する。Linux の Process は、stub が起こしたシェルが Process の監視用の
        // fd を継いでいる間は stub を回収しないので、stub だけを SIGKILL しても pid が残ってしまう。
        // 回収は stub の pid を名指しするので、waitpid(-1) のように他の子を奪わない。
        // macOS の Process はすぐ回収するので、そちらで横から waitpid して取り合わない
        Thread {
            var status: Int32 = 0
            let pid = job.pid
            while waitpid(pid, &status, 0) < 0, errno == EINTR {}
            self.lock.withLock { job.exited = true }
        }.start()
        #endif
    }

    private func bootout(label: String) {
        let removed = lock.withLock { () -> Job? in
            bootouts.append(label)
            guard let index = started.firstIndex(where: { $0.label == label }) else { return nil }
            return started.remove(at: index)
        }
        if let removed, lock.withLock({ removed.isRunning }) { kill(removed.pid, SIGKILL) }
    }

    private func list() -> String {
        let lines = lock.withLock {
            started.map { $0.isRunning ? "\($0.pid)\t0\t\($0.label)" : "-\t0\t\($0.label)" }
        }
        return (["PID\tStatus\tLabel"] + lines).joined(separator: "\n") + "\n"
    }
}

func directPaneJobs() -> DirectPaneJobs { DirectPaneJobs() }
