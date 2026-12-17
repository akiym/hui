import Testing

@testable import HuiCore

@Suite struct AgentIdentityTests {
    @Test func appNamesMapToKinds() {
        #expect(AgentIdentity.kind(forApp: "claude-code") == .claude)
        #expect(AgentIdentity.kind(forApp: "Claude-Code") == .claude)
        #expect(AgentIdentity.kind(forApp: "codex") == .codex)
        #expect(AgentIdentity.kind(forApp: "opencode") == .opencode)
        #expect(AgentIdentity.kind(forApp: "pi") == .pi)
        #expect(AgentIdentity.kind(forApp: "aider") == nil)
        #expect(AgentIdentity.kind(forApp: nil) == nil)
        #expect(AgentIdentity.kind(forApp: "") == nil)
    }

    @Test func everyDetectableKindHasAnAliasOfItsOwnName() {
        for kind in [AgentKind.claude, .codex, .opencode, .pi] {
            #expect(AgentKind.aliases[kind]?.contains(kind.rawValue) == true, "kind=\(kind)")
        }
        #expect(AgentKind.aliases[.other] == nil)
    }

    @Test func otherIsNotAnAppName() {
        #expect(AgentIdentity.kind(forApp: "other") == nil)
        #expect(AgentKind.allCases.contains(.other))
    }
}
