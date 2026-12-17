import Foundation

public struct Pane: Equatable, Sendable {
    public let id: PaneID
    public var title: String
    public var cwd: String
    public var agent: AgentInfo?
    public var pinned = false
    /// huid が前景プロセスから引いた実行ファイル名。永続化しない。
    public var processName: String?
    /// 実行中のコマンドが終わったら huid が通知する指定があるか。huid が持つ状態の写しなので永続化しない。
    public var watching = false

    public init(id: PaneID, title: String = "", cwd: String, agent: AgentInfo? = nil) {
        self.id = id
        self.title = title
        self.cwd = cwd
        self.agent = agent
    }
}
