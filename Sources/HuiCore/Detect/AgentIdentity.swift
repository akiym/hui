// agent の別名は herdr の src/detect/mod.rs から移植(Apache-2.0、NOTICE 参照)
import Foundation

extension AgentKind {
    public static let aliases: [AgentKind: [String]] = [
        .claude: ["claude", "claude-code"],
        .codex: ["codex"],
        .opencode: ["opencode", "opencode2", "open-code"],
        .pi: ["pi"],
    ]
}

public enum AgentIdentity {
    public static func kind(forApp app: String?) -> AgentKind? {
        guard let app else { return nil }
        return kind(forAlias: app.lowercased())
    }

    private static func kind(forAlias name: String) -> AgentKind? {
        AgentKind.aliases.first { $0.value.contains(name) }?.key
    }
}
