import AppKit
import HuiCore
import Testing

@testable import hui

@MainActor
@Suite(.serialized, .timeLimit(.minutes(2))) struct WindowFrameTests {
    @Test func windowFrameIsSavedAndRestoredAcrossSessions() async throws {
        let first = try await AppHarness.make()
        let window = try #require(first.windowController.window)
        let visible = try #require(window.screen ?? NSScreen.main).visibleFrame
        // frameDescriptor は整数で持つので、端数の無い位置にする
        let target = NSRect(
            x: (visible.minX + 40).rounded(.down), y: (visible.minY + 30).rounded(.down), width: 900, height: 600)
        var received: [SessionSnapshot] = []
        first.session.onSnapshotChanged = { received.append($0) }

        window.setFrame(target, display: false)
        #expect(first.session.windowFrame == window.frameDescriptor)
        // 保存はドラッグが落ち着くのを待ってから
        #expect(received.isEmpty)
        try await first.waitUntil("snapshot with window frame") { received.last?.window == window.frameDescriptor }
        #expect(received.count == 1)
        let descriptor = try #require(received.last?.window)
        let state = first.session.state
        let paths = first.serverPaths
        first.tearDown(keepServer: true)

        let second = try await AppHarness.make(state: state, serverPaths: paths, windowFrame: descriptor)
        defer { second.tearDown() }
        #expect(second.windowController.window?.frame == target)
        #expect(second.session.windowFrame == descriptor)
    }

    @Test func windowOpensCenteredWithoutSavedFrame() async throws {
        let app = try await AppHarness.make()
        defer { app.tearDown() }
        let window = try #require(app.windowController.window)
        let preferred = window.frameRect(forContentRect: NSRect(x: 0, y: 0, width: 1200, height: 800)).size
        let visible = try #require(window.screen ?? NSScreen.main).visibleFrame
        if preferred.width <= visible.width && preferred.height <= visible.height {
            #expect(window.frame.size == preferred)
        } else {
            // CI の runner のように画面が小さいと、AppKit が使える領域まで縮める
            #expect(window.frame.width <= visible.width && window.frame.height <= visible.height)
        }
        #expect(app.session.windowFrame == window.frameDescriptor)
    }
}
