import Foundation
import HuiCore

public enum ProtocolVersion {
    public static let current: UInt32 = 2
}

public struct HelloRequest: Codable, Equatable, Sendable {
    public var protocolVersion: UInt32
    public var client: String

    public init(protocolVersion: UInt32, client: String) {
        self.protocolVersion = protocolVersion
        self.client = client
    }
}

public struct HelloReply: Codable, Equatable, Sendable {
    public var protocolVersion: UInt32
    public var version: String
    public var pid: Int32

    public init(protocolVersion: UInt32, version: String, pid: Int32) {
        self.protocolVersion = protocolVersion
        self.version = version
        self.pid = pid
    }
}

public struct ProgramStatus: Codable, Equatable, Sendable {
    public var state: String
    public var kind: String?
    public var progress: Int?
    public var app: String?
    public var title: String?
    public var msg: String?
    /// state が変わった時刻(Unix 時刻のミリ秒)
    public var since: Int64

    public init(
        state: String, kind: String? = nil, progress: Int? = nil, app: String? = nil,
        title: String? = nil, msg: String? = nil, since: Int64
    ) {
        self.state = state
        self.kind = kind
        self.progress = progress
        self.app = app
        self.title = title
        self.msg = msg
        self.since = since
    }

    /// id 付きの報告はここに渡さない
    public static func applying(_ report: ProgramStatusReport, to previous: ProgramStatus?, now: Int64)
        -> ProgramStatus?
    {
        guard report.state != "clear" else { return nil }
        var since = now
        if let previous, isSameState(previous.state, report.state) { since = previous.since }
        return ProgramStatus(
            state: report.state, kind: report.kind, progress: report.progress,
            app: report.app, title: report.title, msg: report.msg, since: since)
    }

    /// 終わった agent を見て done が idle になっても、経過時間の起点は変えないよう、2 つを同じ state として比べる
    private static func isSameState(_ a: String, _ b: String) -> Bool {
        func canonical(_ state: String) -> String { state == "done" ? "idle" : state }
        return canonical(a) == canonical(b)
    }
}

public struct PaneInfo: Codable, Equatable, Sendable {
    public var pane: UUID
    public var cwd: String
    public var pid: Int32
    /// nil は記録が無いこと
    public var status: ProgramStatus?
    /// nil は前景プロセス名がまだ分からないこと
    public var process: String?
    /// nil は古い huid(完了通知の購読を知らない)
    public var watching: Bool?

    public init(
        pane: UUID, cwd: String, pid: Int32, status: ProgramStatus? = nil, process: String? = nil, watching: Bool? = nil
    ) {
        self.pane = pane
        self.cwd = cwd
        self.pid = pid
        self.status = status
        self.process = process
        self.watching = watching
    }
}

public struct PaneListReply: Codable, Equatable, Sendable {
    public var panes: [PaneInfo]

    public init(panes: [PaneInfo]) {
        self.panes = panes
    }
}

public struct KillRequest: Codable, Equatable, Sendable {
    public var pane: UUID

    public init(pane: UUID) {
        self.pane = pane
    }
}

public struct ForegroundRequest: Codable, Equatable, Sendable {
    public var pane: UUID

    public init(pane: UUID) {
        self.pane = pane
    }
}

public struct ForegroundReply: Codable, Equatable, Sendable {
    public var pane: UUID
    public var pid: Int32

    public init(pane: UUID, pid: Int32) {
        self.pane = pane
        self.pid = pid
    }
}

public enum ExitStatus: Codable, Equatable, Sendable {
    case exited(Int32)
    case signaled(Int32)

    /// waitpid の status から。W* マクロは Swift から使えないので手で展開する
    package init(waitStatus status: Int32) {
        self = status & 0x7f == 0 ? .exited((status >> 8) & 0xff) : .signaled(status & 0x7f)
    }

    /// シェルと同じ慣習で、シグナル死は 128 + シグナル番号
    public var relayExitCode: Int32 {
        switch self {
        case .exited(let code): code
        case .signaled(let signal): 128 + signal
        }
    }
}

public struct PaneExitedEvent: Codable, Equatable, Sendable {
    public var pane: UUID
    public var status: ExitStatus
    public var runtimeMilliseconds: UInt64

    public init(pane: UUID, status: ExitStatus, runtimeMilliseconds: UInt64) {
        self.pane = pane
        self.status = status
        self.runtimeMilliseconds = runtimeMilliseconds
    }
}

public struct PaneStatusEvent: Codable, Equatable, Sendable {
    public var pane: UUID
    public var status: ProgramStatus?

    public init(pane: UUID, status: ProgramStatus?) {
        self.pane = pane
        self.status = status
    }
}

public struct PaneProcessEvent: Codable, Equatable, Sendable {
    public var pane: UUID
    public var process: String?

    public init(pane: UUID, process: String?) {
        self.pane = pane
        self.process = process
    }
}

public struct WatchRequest: Codable, Equatable, Sendable {
    public var pane: UUID
    public var watch: Bool

    public init(pane: UUID, watch: Bool) {
        self.pane = pane
        self.watch = watch
    }
}

public struct PaneWatchEvent: Codable, Equatable, Sendable {
    public var pane: UUID
    public var watching: Bool
    public var refusal: String?

    public init(pane: UUID, watching: Bool, refusal: String? = nil) {
        self.pane = pane
        self.watching = watching
        self.refusal = refusal
    }
}

public struct AttachRequest: Codable, Equatable, Sendable {
    public var pane: UUID
    public var cwd: String
    public var env: [String: String]
    public var command: [String]?
    public var shellIntegration: ShellIntegration
    public var cols: UInt16
    public var rows: UInt16

    public init(
        pane: UUID, cwd: String, env: [String: String], command: [String]?, shellIntegration: ShellIntegration,
        cols: UInt16, rows: UInt16
    ) {
        self.pane = pane
        self.cwd = cwd
        self.env = env
        self.command = command
        self.shellIntegration = shellIntegration
        self.cols = cols
        self.rows = rows
    }
}

public struct AttachedReply: Codable, Equatable, Sendable {
    public var pid: Int32

    public init(pid: Int32) {
        self.pid = pid
    }
}

public struct ResizeRequest: Codable, Equatable, Sendable {
    public var cols: UInt16
    public var rows: UInt16

    public init(cols: UInt16, rows: UInt16) {
        self.cols = cols
        self.rows = rows
    }
}

public struct ExitedMessage: Codable, Equatable, Sendable {
    public var status: ExitStatus
    public var runtimeMilliseconds: UInt64

    public init(status: ExitStatus, runtimeMilliseconds: UInt64) {
        self.status = status
        self.runtimeMilliseconds = runtimeMilliseconds
    }
}

public struct NotifyRequest: Codable, Equatable, Sendable {
    public static let maxTitleBytes = 256
    public static let maxSubtitleBytes = 256
    public static let maxBodyBytes = 2048

    public var id: UUID
    public var pane: UUID?
    public var title: String
    public var subtitle: String?
    public var body: String
    public var sound: Bool
    /// 見張りのコマンドが終わった知らせでだけ入る(値が成否)。nil はそれ以外の通知
    public var failed: Bool?

    public init(id: UUID, pane: UUID?, title: String, subtitle: String?, body: String, sound: Bool, failed: Bool? = nil)
    {
        self.id = id
        self.pane = pane
        self.title = title
        self.subtitle = subtitle
        self.body = body
        self.sound = sound
        self.failed = failed
    }

    public func validationError() -> String? {
        if title.utf8.count > Self.maxTitleBytes { return "title exceeds \(Self.maxTitleBytes) bytes" }
        if let subtitle, subtitle.utf8.count > Self.maxSubtitleBytes {
            return "subtitle exceeds \(Self.maxSubtitleBytes) bytes"
        }
        if body.utf8.count > Self.maxBodyBytes { return "body exceeds \(Self.maxBodyBytes) bytes" }
        return nil
    }
}

public struct NotifyReply: Codable, Equatable, Sendable {
    public var delivered: Int
    public var error: String?

    public init(delivered: Int, error: String?) {
        self.delivered = delivered
        self.error = error
    }
}

public struct NotifyEvent: Codable, Equatable, Sendable {
    public var id: UUID
    public var pane: UUID?
    public var title: String
    public var subtitle: String?
    public var body: String
    public var sound: Bool
    public var failed: Bool?

    public init(_ request: NotifyRequest) {
        self.id = request.id
        self.pane = request.pane
        self.title = request.title
        self.subtitle = request.subtitle
        self.body = request.body
        self.sound = request.sound
        self.failed = request.failed
    }
}

extension Frame {
    public init<T: Encodable>(_ type: FrameType, json value: T) throws {
        self.init(type, payload: try JSONEncoder().encode(value))
    }

    public func decode<T: Decodable>(_ type: T.Type) throws -> T {
        try JSONDecoder().decode(type, from: payload)
    }
}
