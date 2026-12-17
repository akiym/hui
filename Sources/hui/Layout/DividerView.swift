import AppKit
import HuiCore

@MainActor
final class DividerView: NSView {
    /// 矩形は superview の座標系
    var divider: Divider {
        didSet {
            if oldValue.axis != divider.axis { window?.invalidateCursorRects(for: self) }
        }
    }

    /// 自身の座標系でフォーカスペインの辺に接する区間。nil なら描かない。
    var highlight: CGRect? {
        didSet { needsDisplay = true }
    }

    // PaneAreaView が flipped なので、frame の差で持ち込んだ区間の y をそのまま使えるようにする。
    override var isFlipped: Bool { true }

    private weak var session: Session?
    private let highlightLayer = CALayer()

    init(divider: Divider, session: Session) {
        self.divider = divider
        self.session = session
        super.init(frame: .zero)
        wantsLayer = true
        // 暗黙アニメーションが走ると区間がリサイズ中にディバイダの上を滑ってにじむ。
        highlightLayer.actions = [
            "frame": NSNull(), "bounds": NSNull(), "position": NSNull(),
            "hidden": NSNull(), "backgroundColor": NSNull(),
        ]
        layer?.addSublayer(highlightLayer)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported for this view")
    }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        layer?.backgroundColor = (session?.ghostty.dividerColor ?? .separatorColor).cgColor
        highlightLayer.frame = highlight ?? .zero
        highlightLayer.backgroundColor = (session?.ghostty.focusBorderColor ?? .controlAccentColor).cgColor
        highlightLayer.isHidden = highlight == nil
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        window?.invalidateCursorRects(for: self)
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: divider.axis == .horizontal ? .resizeLeftRight : .resizeUpDown)
    }

    override func mouseDown(with event: NSEvent) {}

    override func mouseDragged(with event: NSEvent) {
        guard let superview, let session else { return }
        let point = superview.convert(event.locationInWindow, from: nil)
        guard let ratio = divider.ratio(atX: point.x, y: point.y) else { return }
        session.setRatio(ratio, at: divider.path)
    }
}
