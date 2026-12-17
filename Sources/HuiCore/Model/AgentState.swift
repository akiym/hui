import Foundation

// 状態の優先順位は herdr の src/client/shell.rs から移植(Apache-2.0、NOTICE 参照)
/// raw value が優先順位で、ロールアップでは最大値を採る。
public enum AgentState: Int, Comparable, Sendable {
    case unknown = 0
    case idle = 1
    case working = 2
    case done = 3
    case blocked = 4

    public static func < (lhs: AgentState, rhs: AgentState) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

extension AgentState {
    public init?(programStatus state: String) {
        switch state {
        case "working": self = .working
        case "blocked", "error": self = .blocked
        // 未確認の完了(.done)にするかは working からの遷移を見る AgentTracker が決めるので、報告の done は idle で渡す
        case "idle", "done": self = .idle
        default: return nil
        }
    }
}

public enum AgentKind: String, CaseIterable, Sendable {
    case claude
    case codex
    case opencode
    case pi
    /// 7501 で報告するが、別名表に無い agent
    case other
}

public struct AgentInfo: Equatable, Sendable {
    public var kind: AgentKind
    public var state: AgentState
    public var app: String?
    public var since: Date?
    /// 2 行目にセッション名の代わりに出す文言。終わったコマンドの Done の行だけが持つ
    public var summary: String?
    /// 終わったコマンドが失敗した印。Done の行だけが立てる
    public var failed: Bool

    public init(
        kind: AgentKind, state: AgentState, app: String? = nil, since: Date? = nil,
        summary: String? = nil, failed: Bool = false
    ) {
        self.kind = kind
        self.state = state
        self.app = app
        self.since = since
        self.summary = summary
        self.failed = failed
    }

    public func label(paneTitle: String) -> String? {
        summary ?? TerminalTitle.sessionName(paneTitle, kind: kind)
    }
}
