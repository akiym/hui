import AppKit
import Carbon.HIToolbox
import HuiCore
import Testing

@testable import hui

@MainActor
@Suite(.serialized, .timeLimit(.minutes(2))) struct SurfaceSwallowTests {
    @Test func swallowNextKeyUpMarksReturnEscapeAndOthers() async throws {
        let app = try await AppHarness.make()
        defer { app.tearDown() }
        let view = app.focusedView
        view.swallowNextKeyUp(keyCode: UInt16(kVK_Return))
        #expect(view.swallowedKeyCodes.contains(UInt16(kVK_Return)))
        view.swallowNextKeyUp(keyCode: UInt16(kVK_Escape))
        #expect(view.swallowsEscapeUp)
        view.swallowNextKeyUp(keyCode: KeyEvents.keyCodeN)
        #expect(view.swallowedKeyCodes.contains(KeyEvents.keyCodeN))
        view.keyUp(with: KeyEvents.up("n", keyCode: KeyEvents.keyCodeN))
        #expect(!view.swallowedKeyCodes.contains(KeyEvents.keyCodeN))
    }

    @Test func paletteActionsCallBackWithTheirScope() async throws {
        let app = try await AppHarness.make()
        defer { app.tearDown() }
        var scopes: [PaletteScope] = []
        app.session.onCommandPalette = { scopes.append($0) }
        app.session.perform(.commandPalette)
        app.session.perform(.agentPalette)
        #expect(scopes == [.all, .agents])
    }
}
