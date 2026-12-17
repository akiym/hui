import AppKit
import HuiCore
import Testing

@testable import hui

@MainActor
@Suite(.serialized, .timeLimit(.minutes(2))) struct PaneBorderTests {
    @Test func singlePaneFillsTheWholeArea() async throws {
        let app = try await AppHarness.make()
        defer { app.tearDown() }
        let view = app.focusedView
        #expect(view.frame == app.paneArea.bounds)
    }

    @Test func focusedPaneHighlightsOnlyTheDividerSegmentsItTouches() async throws {
        let app = try await AppHarness.make()
        defer { app.tearDown() }
        app.session.perform(.splitVertical)  // 左 | 右(フォーカスは右)
        app.session.perform(.splitHorizontal)  // 右を上下に(フォーカスは右下)
        let dividers = app.paneArea.subviews.compactMap { $0 as? DividerView }
        let vertical = try #require(dividers.first { $0.divider.path == [] })
        let horizontal = try #require(dividers.first { $0.divider.path == [.second] })
        let t = CGFloat(PaneAreaView.dividerThickness)

        // 右下: 縦線は右下の上辺 - t から下端まで、横線は全体
        let bottomRight = try #require(vertical.highlight)
        #expect(abs(bottomRight.maxY - vertical.bounds.maxY) < 0.01)
        // ratio 0.5 なので右下の上辺は midY + 0.5、そこから t 戻った位置が区間の始まり
        #expect(abs(bottomRight.minY - (vertical.bounds.midY + 0.5 - t)) < 0.01)
        #expect(horizontal.highlight == horizontal.bounds)

        app.session.perform(.focusPaneUp)
        // 右上: 縦線は上端から右上の下辺 + t まで
        let topRight = try #require(vertical.highlight)
        #expect(topRight.minY == 0)
        #expect(abs(topRight.maxY - (vertical.bounds.midY - 0.5 + t)) < 0.01)
        #expect(horizontal.highlight == horizontal.bounds)

        app.session.perform(.focusPaneLeft)
        // 左: 縦線は全体、横線には色が付かない
        #expect(vertical.highlight == vertical.bounds)
        #expect(horizontal.highlight == nil)
    }
}
