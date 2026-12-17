import Darwin
import Foundation

@testable import HuiServer

/// E2E の hui を gui ドメインの使い捨ての launchd ジョブとして起動する。
/// テストランナーの子として起動すると、ランナーが属する coalition(hui のペインで回していれば本物の huid のもの)に入り、
/// hui の終了時に loginwindow がその coalition ごと SIGTERM することがある
enum E2ELaunchd {
    static let labelPrefix = "com.akiym.hui.e2e."

    struct Job {
        let label: String
        let pid: pid_t
        let plist: URL
    }

    /// launchd のジョブはテストプロセスの環境を継がないので、hui に渡す環境はすべて `environment` で明示する
    static func start(
        executable: URL, environment: [String: String], standardError: URL, directory: URL,
        pidTimeout: Duration = .seconds(5)
    ) async throws -> Job {
        removeLeftovers()
        var ts = timespec()
        clock_gettime(CLOCK_REALTIME, &ts)
        let nanos = UInt64(ts.tv_sec) * 1_000_000_000 + UInt64(ts.tv_nsec)
        let label = "\(labelPrefix)\(getpid()).\(nanos)"
        let plist = directory.appending(path: "\(label).plist")
        let contents = LaunchdJob.plist(
            label: label, arguments: [executable.path], environment: LaunchdJob.plistSafeEnvironment(environment),
            standardOutPath: "/dev/null", standardErrorPath: standardError.path)
        try Data(contents.utf8).write(to: plist)
        do {
            try Launchctl.bootstrap(plistAt: plist)
        } catch {
            try? FileManager.default.removeItem(at: plist)
            throw error
        }

        // bootstrap が通っても BTM に拒まれると hui は起動しないので、pid が取れるまでを起動の成功とみなす
        let deadline = ContinuousClock.now + pidTimeout
        do {
            while true {
                if let output = try? Launchctl.print(label: label), let pid = LaunchdJob.printedPID(output) {
                    return Job(label: label, pid: pid, plist: plist)
                }
                if ContinuousClock.now >= deadline { break }
                try await Task.sleep(for: .milliseconds(100))
            }
        } catch {
            remove(Job(label: label, pid: 0, plist: plist))
            throw error
        }
        let detail = (try? Launchctl.print(label: label)) ?? ""
        remove(Job(label: label, pid: 0, plist: plist))
        throw E2EError("launchd did not start \(label) within \(pidTimeout)\n\(detail)")
    }

    /// hui が終わった直後は launchd の記録がまだ更新されていないことがあるので、`timeout` まで引き直す
    static func lastExitCode(of job: Job, timeout: Duration = .seconds(2)) async -> Int32? {
        let deadline = ContinuousClock.now + timeout
        while true {
            if let output = try? Launchctl.print(label: job.label),
                let code = LaunchdJob.printedLastExitCode(output)
            {
                return code
            }
            if ContinuousClock.now >= deadline { return nil }
            try? await Task.sleep(for: .milliseconds(100))
        }
    }

    static func remove(_ job: Job) {
        try? Launchctl.bootout(label: job.label)
        try? FileManager.default.removeItem(at: job.plist)
    }

    /// 前の実行がクラッシュして残したジョブを片付ける。並行して走る別の swift test のジョブを消さないよう、
    /// label に埋めた pid の持ち主がもう生きていないものだけを対象にする
    static func removeLeftovers() {
        guard let listing = try? Launchctl.run(["list"]) else { return }
        for label in LaunchdJob.labels(in: listing, prefix: labelPrefix) {
            guard let owner = LaunchdJob.pid(ofLabel: label, prefix: labelPrefix),
                kill(owner, 0) == -1, errno == ESRCH
            else { continue }
            try? Launchctl.bootout(label: label)
        }
    }

    static func resourceCoalition(of pid: pid_t) -> UInt64? {
        let flavor: Int32 = 20  // PROC_PIDCOALITIONINFO
        // struct proc_pidcoalitioninfo: coalition id × 2(resource, jetsam)+ reserved × 3
        var info = [UInt64](repeating: 0, count: 5)
        let size = Int32(MemoryLayout<UInt64>.stride * info.count)
        let read = info.withUnsafeMutableBytes { proc_pidinfo(pid, flavor, 0, $0.baseAddress, size) }
        guard read > 0 else { return nil }
        return info[0]
    }
}
