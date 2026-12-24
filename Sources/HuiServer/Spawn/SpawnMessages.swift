import Foundation

/// ワーカーを起こしてほしいという頼み。起こすのは常に sbxwrap で、コマンド行は hui が組み立てる(`WorkerCommand`)ので、
/// 任意のコマンドや sbxwrap のオプションを入れる場所は無い
public struct SpawnRequest: Codable, Equatable, Sendable {
    /// sbxwrap の huibridge と同じ値にそろえる
    public static let agents = ["claude"]
    public static let maxTitleBytes = 80
    public static let maxPromptBytes = 32 * 1024
    static let maxWorktreeBytes = 100

    public var id: UUID
    /// 頼んだ側のペイン
    public var pane: UUID
    public var dir: String
    public var agent: String
    public var title: String
    public var worktree: String?
    /// 起こすと sandbox が新しく作られるか。人に見せるためだけに運ぶ
    public var newSandbox: Bool
    public var prompt: String

    public init(
        id: UUID, pane: UUID, dir: String, agent: String, title: String, worktree: String? = nil,
        newSandbox: Bool = false, prompt: String
    ) {
        self.id = id
        self.pane = pane
        self.dir = dir
        self.agent = agent
        self.title = title
        self.worktree = worktree
        self.newSandbox = newSandbox
        self.prompt = prompt
    }

    public func validationError() -> String? {
        if !dir.hasPrefix("/") || Self.hasControl(dir) { return "--dir takes an absolute path" }
        if !Self.agents.contains(agent) { return "--agent takes \(Self.agents.joined(separator: " or "))" }
        if Self.isBlank(title) { return "a title is required" }
        if title.utf8.count > Self.maxTitleBytes { return "title exceeds \(Self.maxTitleBytes) bytes" }
        if Self.hasControl(title) { return "title must be a single line of text" }
        if let worktree, !Self.isAcceptableBranch(worktree) { return "not an acceptable branch name" }
        if Self.isBlank(prompt) { return "a prompt is required" }
        if prompt.utf8.count > Self.maxPromptBytes { return "prompt exceeds \(Self.maxPromptBytes) bytes" }
        // 引数として渡すので、NUL の後ろは黙って切れてしまう
        if prompt.utf8.contains(0) { return "prompt must be text" }
        return nil
    }

    /// git より厳しくし、引数・パス・人への表示のどれに使っても安全な名前だけを通す
    static func isAcceptableBranch(_ name: String) -> Bool {
        guard name.utf8.count <= maxWorktreeBytes, !name.contains(".."), !name.hasSuffix(".") else { return false }
        return name.split(separator: "/", omittingEmptySubsequences: false).allSatisfy { part in
            guard let first = part.unicodeScalars.first, isWord(first), !part.hasSuffix(".lock") else { return false }
            return part.unicodeScalars.allSatisfy { isWord($0) || $0 == "." || $0 == "-" }
        }
    }

    private static func isWord(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar {
        case "a"..."z", "A"..."Z", "0"..."9", "_": true
        default: false
        }
    }

    private static func hasControl(_ text: String) -> Bool {
        text.unicodeScalars.contains { $0.properties.generalCategory == .control }
    }

    private static func isBlank(_ text: String) -> Bool {
        text.unicodeScalars.allSatisfy(\.properties.isWhitespace)
    }
}

/// 頼みを huid が受け付けたか。人の答えは後から `SpawnAnswer` で届く
public struct SpawnReply: Codable, Equatable, Sendable {
    public var error: String?

    public init(error: String?) {
        self.error = error
    }
}

public struct SpawnAnswer: Codable, Equatable, Sendable {
    public enum Outcome: Codable, Equatable, Sendable {
        /// 起こしたワーカーのペイン
        case launched(UUID)
        case denied
        case failed(String)
    }

    public var id: UUID
    public var outcome: Outcome

    public init(id: UUID, outcome: Outcome) {
        self.id = id
        self.outcome = outcome
    }
}

/// 頼んだ側がいなくなったので、もう尋ねなくてよい
public struct SpawnWithdrawnEvent: Codable, Equatable, Sendable {
    public var id: UUID

    public init(id: UUID) {
        self.id = id
    }
}
