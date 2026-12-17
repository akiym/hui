import Foundation
import HuiCore
import Testing

@testable import HuiServer

@Test func attachEnvironmentRoundTrips() {
    let env = AttachEnvironment(
        socketPath: "/tmp/s.sock", pane: UUID(), cwd: "/tmp/a b", command: ["/bin/bash", "--norc"], integration: .none)
    var merged = ["TERM": "xterm-ghostty"]
    merged.merge(env.environmentVariables()) { _, new in new }
    #expect(merged["HUI_ATTACH_COMMAND"] == "[\"/bin/bash\",\"--norc\"]")
    #expect(AttachEnvironment.parse(&merged) == env)
    #expect(merged == ["TERM": "xterm-ghostty"])
    var missing = ["TERM": "x"]
    #expect(AttachEnvironment.parse(&missing) == nil)
    let noCommand = AttachEnvironment(
        socketPath: "/tmp/s.sock", pane: env.pane, cwd: "/", command: nil, integration: .detect)
    #expect(noCommand.environmentVariables()["HUI_ATTACH_COMMAND"] == nil)
}

@Test func attachEnvironmentParseRemovesKeysEvenWhenInvalid() {
    let env = AttachEnvironment(socketPath: "/s", pane: UUID(), cwd: "/", command: ["sh"], integration: .zsh)
    var badIntegration = env.environmentVariables().merging(["X": "1"]) { $1 }
    badIntegration[AttachEnvironment.integrationKey] = "nope"
    #expect(AttachEnvironment.parse(&badIntegration) == nil)
    #expect(badIntegration == ["X": "1"])

    var badCommand = env.environmentVariables()
    badCommand[AttachEnvironment.commandKey] = "not json"
    #expect(AttachEnvironment.parse(&badCommand) == nil)
    #expect(badCommand.isEmpty)

    var badPane = env.environmentVariables()
    badPane[AttachEnvironment.paneKey] = "x"
    #expect(AttachEnvironment.parse(&badPane) == nil)
    #expect(badPane.isEmpty)
}
