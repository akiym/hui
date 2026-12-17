import Foundation
import HuiServer

#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// ペインの stub を別の launchd ジョブとして起こし・外し・一覧する手段。テストでは launchd を通さないものに差し替える
public struct PaneJobs: Sendable {
    /// arguments を one-shot のジョブとして起こす
    public var bootstrap: @Sendable (_ label: String, _ arguments: [String]) throws -> Void
    public var bootout: @Sendable (_ label: String) throws -> Void
    /// `launchctl list` と同じ形(PID<TAB>Status<TAB>Label)の文字列
    public var list: @Sendable () throws -> String

    public init(
        bootstrap: @escaping @Sendable (_ label: String, _ arguments: [String]) throws -> Void,
        bootout: @escaping @Sendable (_ label: String) throws -> Void,
        list: @escaping @Sendable () throws -> String
    ) {
        self.bootstrap = bootstrap
        self.bootout = bootout
        self.list = list
    }
}

extension PaneJobs {
    /// stub は SIGTERM を無視するので、動いたまま bootout すると launchd の終了待ちのあいだ huid のループが止まる。
    /// 先に stub を SIGKILL してから外す。runningStub は、その label の stub だと分かっている動いている pid だけ
    func remove(_ label: String, runningStub: pid_t?) throws {
        if let runningStub, runningStub > 0 { kill(runningStub, SIGKILL) }
        try bootout(label)
    }

    /// stub の pid が分からないときに。list のその label の行の PID を stub とみなす
    func remove(_ label: String) throws {
        let stub = (try? list()).flatMap { output in
            LaunchdJob.runningPIDs(in: output, prefix: label).first { $0.label == label }?.pid
        }
        try remove(label, runningStub: stub)
    }
}

#if os(macOS)
extension PaneJobs {
    /// ログインしているユーザーの gui ドメインに立てる
    public static func launchctl(paths: ServerPaths) -> PaneJobs {
        PaneJobs(
            bootstrap: { label, arguments in
                try Launchctl.bootstrapPane(label: label, arguments: arguments, paths: paths)
            },
            bootout: { label in try Launchctl.bootout(label: label) },
            list: { try Launchctl.run(["list"]) })
    }
}
#endif

/// ペインのシェルを huid と同じ coalition で直接起こすか、ペインごとのジョブの中の stub に起こさせるか
public enum PaneIsolation: Sendable {
    case none
    case jobs(PaneJobs)
}
