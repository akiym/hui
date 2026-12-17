import AppKit

/// copy mode のカーソル。SurfaceView の layer は libghostty が差し替えるので、上に重ねた view に描く。
@MainActor
final class CopyCursorView: NSView {
    var color: NSColor = .textColor {
        didSet { needsDisplay = true }
    }

    init() {
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported for this view")
    }

    override func draw(_ dirtyRect: NSRect) {
        color.setFill()
        bounds.fill()
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }
}
