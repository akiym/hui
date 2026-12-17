import Foundation

extension AgentInfo {
    /// claude "Claude Code"、codex "Codex"、opencode "OpenCode"、pi "pi"、other は app(無ければ "Agent")
    public var displayName: String {
        switch kind {
        case .claude: return "Claude Code"
        case .codex: return "Codex"
        case .opencode: return "OpenCode"
        case .pi: return "pi"
        case .other:
            guard let app, !app.isEmpty else { return "Agent" }
            return app
        }
    }
}

public struct AgentNotice: Equatable, Sendable {
    public var title: String
    public var subtitle: String?
    public var body: String

    init(title: String, subtitle: String?, body: String) {
        self.title = title
        self.subtitle = subtitle
        self.body = body
    }

    public init(title: String, subtitle: String?, location: String?, message: String?) {
        self.title = title
        self.subtitle = subtitle.flatMap { $0.isEmpty ? nil : $0 }
        body = [location, message].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n")
    }

    public init(
        agent: AgentInfo, transition: AgentTransition, workspace: String, tab: String,
        session: String?, message: String?
    ) {
        let verb: String
        switch transition {
        case .request: verb = "needs you"
        case .done: verb = "finished"
        }
        title = "\(agent.displayName) \(verb)"
        subtitle = session.flatMap { $0.isEmpty ? nil : $0 }
        body = "\(workspace) · \(tab)"
        if let message, !message.isEmpty {
            body += "\n" + message
        }
    }
}
