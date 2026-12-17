import AppKit
import Testing

@testable import hui

@MainActor
struct WindowDragViewTests {
    private func makeView() -> (WindowDragView, NSWindow) {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 200, height: 100),
            styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let view = WindowDragView(frame: NSRect(x: 0, y: 0, width: 200, height: 28))
        window.contentView = view
        return (view, window)
    }

    private func mouseDown(in window: NSWindow, clickCount: Int) throws -> NSEvent {
        try #require(
            NSEvent.mouseEvent(
                with: .leftMouseDown, location: NSPoint(x: 10, y: 10), modifierFlags: [], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: clickCount, pressure: 1))
    }

    @Test func doubleClickZoomsInsteadOfDragging() throws {
        let (view, window) = makeView()
        var zoomed: [NSWindow] = []
        var dragged = 0
        view.onDoubleClick = { zoomed.append($0) }
        view.onDrag = { _, _ in dragged += 1 }
        view.mouseDown(with: try mouseDown(in: window, clickCount: 2))
        #expect(zoomed.count == 1)
        #expect(zoomed.first === window)
        #expect(dragged == 0)
    }

    @Test func singleClickDragsTheWindow() throws {
        let (view, window) = makeView()
        var zoomed = 0
        var dragged: [NSWindow] = []
        view.onDoubleClick = { _ in zoomed += 1 }
        view.onDrag = { window, _ in dragged.append(window) }
        view.mouseDown(with: try mouseDown(in: window, clickCount: 1))
        #expect(dragged.count == 1)
        #expect(dragged.first === window)
        #expect(zoomed == 0)
    }

    @Test func acceptsFirstMouseSoAnInactiveWindowDragsOnTheFirstClick() {
        let (view, _) = makeView()
        #expect(view.acceptsFirstMouse(for: nil))
    }
}
