import Foundation

/// ワーカーを起こしてよいかを尋ねる画面の文面
public struct WorkerPrompt: Equatable, Sendable {
    public struct Row: Equatable, Sendable {
        public var label: String
        public var value: String
    }

    public var requester: String
    public var directory: String
    public var agent: String
    public var title: String
    public var worktree: String?
    public var newSandbox: Bool
    public var prompt: String
    public var home: String

    public init(
        requester: String, directory: String, agent: String, title: String, worktree: String?, newSandbox: Bool,
        prompt: String, home: String
    ) {
        self.requester = requester
        self.directory = directory
        self.agent = agent
        self.title = title
        self.worktree = worktree
        self.newSandbox = newSandbox
        self.prompt = prompt
        self.home = home
    }

    public static let denyButtonTitle = "Deny"
    public static let startButtonTitle = "Start Worker"

    public var message: String {
        "\"\(line(requester))\" wants to start a worker"
    }

    public var rows: [Row] {
        var rows = [
            Row(label: "Title", value: line(title)),
            Row(label: "Directory", value: line(CloseSpacePrompt.abbreviateHome(directory, home: home))),
            Row(label: "Agent", value: "\(line(agent)) (sbxwrap)"),
        ]
        if let worktree { rows.append(Row(label: "Worktree", value: line(worktree))) }
        rows.append(Row(label: "Sandbox", value: newSandbox ? "Creates a new sandbox" : "Uses the existing sandbox"))
        return rows
    }

    /// 見えている範囲の外に続きがあると分かるよう、行数を添える
    public var promptHeading: String {
        let count = prompt.split(separator: "\n", omittingEmptySubsequences: false).count
        return count == 1 ? "Prompt" : "Prompt (\(count) lines)"
    }

    public var visiblePrompt: String { VisibleText.escaping(prompt, multiline: true) }

    private func line(_ text: String) -> String { VisibleText.escaping(text, multiline: false) }
}
