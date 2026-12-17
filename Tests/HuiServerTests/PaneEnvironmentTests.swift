import Foundation
import Testing

@testable import HuiServer

@Suite(.serialized) struct PaneEnvironmentTests {
    @Test func paneEnvironmentParsesUUIDOnly() {
        let id = UUID()
        #expect(PaneEnvironment.pane(in: ["HUI_PANE": id.uuidString]) == id)
        #expect(PaneEnvironment.pane(in: ["HUI_PANE": "not-a-uuid"]) == nil)
        #expect(PaneEnvironment.pane(in: [:]) == nil)
    }

    @Test func newPaneShellSeesItsPaneID() async throws {
        try await withRelays { relays, _ in
            let pane = UUID()
            let relay = relays.attach(pane)
            _ = try await relay.waitForAttach()
            relay.type("echo pane=$HUI_PANE\n")
            try await relay.waitForOutput("pane=\(pane.uuidString)")
        }
    }
}
