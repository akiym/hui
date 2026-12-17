import AppKit

/// copy mode 中のペインの内側に描く枠。SurfaceView の layer は libghostty が差し替えるので、上に重ねた view に描く。
@MainActor
final class CopyModeBorderView: NSView {
    struct Corners: OptionSet {
        let rawValue: Int
        static let topLeft = Corners(rawValue: 1 << 0)
        static let topRight = Corners(rawValue: 1 << 1)
        static let bottomLeft = Corners(rawValue: 1 << 2)
        static let bottomRight = Corners(rawValue: 1 << 3)
    }

    private static let width: CGFloat = 2

    /// ウィンドウの角に接していて、ウィンドウと同じ半径で丸める角。
    var roundedCorners: Corners = [] {
        didSet { if oldValue != roundedCorners { needsDisplay = true } }
    }
    var cornerRadius: CGFloat = 0 {
        didSet { if oldValue != cornerRadius { needsDisplay = true } }
    }

    init() {
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported for this view")
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.systemYellow.setStroke()
        let path = Self.path(
            in: bounds.insetBy(dx: Self.width / 2, dy: Self.width / 2),
            corners: roundedCorners,
            // 線の中心はウィンドウの縁より線幅の半分だけ内側を通るので、その分だけ半径を詰めると同心になる
            radius: max(cornerRadius - Self.width / 2, 0))
        path.lineWidth = Self.width
        path.stroke()
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    /// view は flipped ではないので、minY が下になる。
    private static func path(in rect: NSRect, corners: Corners, radius: CGFloat) -> NSBezierPath {
        func r(_ corner: Corners) -> CGFloat { corners.contains(corner) ? radius : 0 }
        let path = NSBezierPath()
        path.move(to: NSPoint(x: rect.minX + r(.bottomLeft), y: rect.minY))
        path.line(to: NSPoint(x: rect.maxX - r(.bottomRight), y: rect.minY))
        path.appendArc(
            withCenter: NSPoint(x: rect.maxX - r(.bottomRight), y: rect.minY + r(.bottomRight)),
            radius: r(.bottomRight), startAngle: 270, endAngle: 360)
        path.line(to: NSPoint(x: rect.maxX, y: rect.maxY - r(.topRight)))
        path.appendArc(
            withCenter: NSPoint(x: rect.maxX - r(.topRight), y: rect.maxY - r(.topRight)),
            radius: r(.topRight), startAngle: 0, endAngle: 90)
        path.line(to: NSPoint(x: rect.minX + r(.topLeft), y: rect.maxY))
        path.appendArc(
            withCenter: NSPoint(x: rect.minX + r(.topLeft), y: rect.maxY - r(.topLeft)),
            radius: r(.topLeft), startAngle: 90, endAngle: 180)
        path.line(to: NSPoint(x: rect.minX, y: rect.minY + r(.bottomLeft)))
        path.appendArc(
            withCenter: NSPoint(x: rect.minX + r(.bottomLeft), y: rect.minY + r(.bottomLeft)),
            radius: r(.bottomLeft), startAngle: 180, endAngle: 270)
        path.close()
        return path
    }
}
