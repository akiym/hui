import AppKit
import SwiftUI
import Testing

@testable import hui

@MainActor
@Suite(.serialized, .timeLimit(.minutes(2))) struct WindowChromeTests {
    @Test func titlebarIsHiddenAndTabBarFillsIt() async throws {
        let app = try await AppHarness.make()
        defer { app.tearDown() }
        let window = try #require(app.windowController.window)
        window.layoutIfNeeded()
        #expect(window.styleMask.contains(.fullSizeContentView))
        #expect(window.titleVisibility == .hidden)
        #expect(window.titlebarAppearsTransparent)
        #expect(window.titlebarSeparatorStyle == .none)
        #expect(window.appearance?.name == .darkAqua)
        let tabBar = try #require(app.session.tabBarView as? NSHostingView<TabBarView>)
        #expect(tabBar.safeAreaRegions.isEmpty)
        let contentView = try #require(window.contentView)
        let inset = contentView.safeAreaInsets.top
        #expect(inset > 0)
        #expect(tabBar.frame.height == inset)
        let contentTop = contentView.convert(contentView.bounds, to: nil).maxY
        #expect(tabBar.convert(tabBar.bounds, to: nil).maxY == contentTop)
        #expect(app.paneArea.convert(app.paneArea.bounds, to: nil).maxY == contentTop - inset)
    }

    @Test func sidebarBandCoversTheTitlebar() async throws {
        let app = try await AppHarness.make()
        defer { app.tearDown() }
        let window = try #require(app.windowController.window)
        window.layoutIfNeeded()
        let contentView = try #require(window.contentView)
        let inset = contentView.safeAreaInsets.top
        #expect(inset > 0)
        let splitView = try #require(contentView as? NSSplitView)
        let sidebar = try #require(splitView.arrangedSubviews.first)
        let band = try #require(Self.firstDragView(in: sidebar))
        let frame = band.convert(band.bounds, to: nil)
        #expect(frame.height == inset)
        #expect(frame.maxY == contentView.convert(contentView.bounds, to: nil).maxY)
        #expect(frame.width == sidebar.frame.width)
    }

    private static func firstDragView(in view: NSView) -> WindowDragView? {
        if let found = view as? WindowDragView { return found }
        for subview in view.subviews {
            if let found = firstDragView(in: subview) { return found }
        }
        return nil
    }
}
