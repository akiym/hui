import AppKit
import SwiftUI

// SwiftUI の WindowDragGesture は押した瞬間に AppKit の移動ループへ入り、離すまでイベントを独占するので
// 重ねた TapGesture(count: 2) に 2 回目のクリックが届かない。タイトルバーと同じく AppKit の 1 本の mouseDown で
// ドラッグとダブルクリック拡大を振り分ける。
final class WindowDragView: NSView {
    var onDoubleClick: (NSWindow) -> Void = { $0.performZoom(nil) }
    var onDrag: (NSWindow, NSEvent) -> Void = { $0.performDrag(with: $1) }

    // 非アクティブなウィンドウでもタイトルバーと同様に最初のクリックで掴めるようにする
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        guard let window else { return }
        if event.clickCount == 2 {
            onDoubleClick(window)
        } else {
            onDrag(window, event)
        }
    }
}

private struct WindowDragArea: NSViewRepresentable {
    func makeNSView(context: Context) -> WindowDragView { WindowDragView() }
    func updateNSView(_ nsView: WindowDragView, context: Context) {}
}

extension View {
    /// 掴むとウィンドウが動き、ダブルクリックで拡大する。タブや + など自分でクリックを受ける view が手前にあればそちらが勝つ
    func windowDragArea() -> some View {
        overlay(WindowDragArea())
    }
}
