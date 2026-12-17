// Ghostty v1.4.0 macos/Sources/Ghostty/Surface View/SurfaceView_AppKit.swift, OSSurfaceView.swift から移植(MIT)
import AppKit
import Combine
import GhosttyKit
import HuiCore
import QuartzCore
import os

private let logger = Logger(category: "ghostty")

@MainActor
final class SurfaceView: NSView, @preconcurrency NSTextInputClient {
    let paneID: PaneID
    private(set) var surface: ghostty_surface_t?

    // GhosttyApp は 1 つを共有するので、surface 単位の通知(title / pwd / close)はこの surface を持つ Session へ直接届ける。
    // GhosttyApp.delegate 経由だと、テストで複数の Session が同時に生きるとき最後に作られた Session に全部流れる
    weak var delegate: GhosttyAppDelegate?
    var onFocus: ((PaneID) -> Void)?
    var onPaneDrag: ((PaneDragEvent) -> Void)?
    weak var keyRouter: KeyRouter?

    // libghostty の surface も focused = true で始まるので揃える
    private(set) var focused: Bool = true

    enum ClipboardPromptPending {
        case confirm(state: UnsafeMutableRawPointer?)
        case write
    }

    var clipboardPromptPending: ClipboardPromptPending?

    enum SearchDirection { case next, previous }

    var searchState: SearchState?
    var searchBar: SearchBarHostingView?
    var onSearchBarChanged: (() -> Void)?
    /// 検索欄がフォーカスを得た。フォーカスの無いペインのバーをクリックしたときにペインのフォーカスを追従させる
    var onSearchBarFocus: ((PaneID) -> Void)?
    // 検索欄の Esc で端末に戻ると、その Esc の keyUp だけがここに届く。押下を受けていないキーの離しを pty に報告しないため 1 回捨てる
    var swallowsEscapeUp = false
    // 押下が端末へ届かなかったキーの離しも端末へ流さない。kitty の report-events 下では離しだけで libghostty が選択を消し、最下行へスクロールする
    var swallowedKeyCodes: Set<UInt16> = []
    // ジャンプ直後に Return を押し続けると、端末へ移ったあとのリピートが copyAndExit になってしまう。swallowedKeyCodes の所属では j のような正当なリピートまで捨てるので別に持つ
    var swallowsReturnRepeat = false
    var searchNeedleCancellable: AnyCancellable?

    var markedText = NSMutableAttributedString()

    /// Space 前だけ非 nil。view のポイント、左上原点(PaneAreaView が自分の座標に直す)
    var copyCursorFrame: CGRect?
    var onCopyCursorChanged: (() -> Void)?
    struct CopyModeState {
        var cursor: CopyModeCursor
        var anchored = false
        var searchDirection: CopyModeSearch.Direction = .forward
        var searchOpened = false
        var cache: (needle: String, total: Int, occurrences: [Int])?
        var lastJump: (column: Int, row: Int, offset: Int)?
    }
    var copyMode: CopyModeState?
    var copyCursorCell: (column: Int, row: Int)? {
        copyMode.flatMap { $0.anchored ? nil : ($0.cursor.column, $0.cursor.row) }
    }

    // keyDown の最中だけ非 nil になり、interpretKeyEvents から来た insertText をここに溜める
    var keyTextAccumulator: [String]?

    var leadSurrogate: LeadSurrogate?

    // performKeyEquivalent と doCommand の間で同じ command 付きイベントかを見分けるための timestamp。
    // NSEvent の同一性比較は信用できないので timestamp を ID に使う
    var lastPerformKeyEvent: TimeInterval?

    var currentCursor: NSCursor = .iBeam
    var mouseOverSurface = false
    // 押した瞬間の修飾キーで決め、離すまで変えない。途中で ⌥⌘ を離しても端末へ半端な押下を渡さないため
    var draggingPane = false

    override var acceptsFirstResponder: Bool { true }

    init(paneID: PaneID, backgroundColor: NSColor) {
        self.paneID = paneID
        // renderer が何かを描けるよう、layer の bounds がゼロにならない初期サイズにしておく
        super.init(frame: NSRect(x: 0, y: 0, width: 800, height: 600))

        // libghostty の Metal renderer は surface 作成時に自前の layer を view に差し替える。
        // それまでの仮の backing layer として CAMetalLayer を持たせておく。
        // 最初のフレームが描かれるまでウィンドウ背景が透けないよう、端末の背景色を塗っておく
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        layer?.backgroundColor = backgroundColor.cgColor

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(windowDidChangeScreen(_:)),
            name: NSWindow.didChangeScreenNotification,
            object: nil)

        registerForDraggedTypes(Self.dropTypes)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported for this view")
    }

    isolated deinit {
        close()
    }

    override func makeBackingLayer() -> CALayer {
        CAMetalLayer()
    }

    func attach(_ surface: ghostty_surface_t) {
        self.surface = surface
        updateTrackingAreas()
        updateDisplayID()
        viewDidChangeBackingProperties()
    }

    func close() {
        guard let surface else { return }
        self.surface = nil
        // libghostty は complete / deny されるまで要求を持ち続けるので、確認の途中で閉じたら surface を解放する前に断る
        if case .confirm(let state) = clipboardPromptPending {
            ghostty_surface_deny_clipboard_request(surface, state)
        }
        clipboardPromptPending = nil
        copyMode = nil
        copyCursorFrame = nil
        // surface を解放するので end_search は送らない
        let hadSearchBar = searchBar != nil
        searchNeedleCancellable = nil
        searchState = nil
        searchBar = nil
        ghostty_surface_free(surface)
        if hadSearchBar { onSearchBarChanged?() }
    }

    // MARK: - State

    func setFocused(_ focused: Bool) {
        focusDidChange(focused)
    }

    func setOccluded(_ occluded: Bool) {
        guard let surface else { return }
        // libghostty は隠れた surface の swap chain を解放するが、layer の display は可視かどうかを見ずに描いて
        // 作り直す。隠れたペインにも frame を当てるので、bounds の変化で display が呼ばれないようにしておく。
        // 作り直された後は同じ値の occlusion が捨てられ、次に表示して隠すまで解放されない
        let wasOccluded = layer?.needsDisplayOnBoundsChange == false
        layer?.needsDisplayOnBoundsChange = !occluded
        // C 側の引数は「見えているか」なので反転して渡す
        ghostty_surface_set_occlusion(surface, !occluded)
        // 隠れている間の bounds の変化は描かれていない
        if wasOccluded, !occluded { layer?.setNeedsDisplay() }
    }

    func readScreenText() -> String? {
        guard let surface else { return nil }
        let size = ghostty_surface_size(surface)
        guard size.columns > 0, size.rows > 0 else { return "" }

        var text = ghostty_text_s()
        let selection = ghostty_selection_s(
            top_left: ghostty_point_s(
                tag: GHOSTTY_POINT_ACTIVE,
                coord: GHOSTTY_POINT_COORD_EXACT,
                x: 0,
                y: 0),
            bottom_right: ghostty_point_s(
                tag: GHOSTTY_POINT_ACTIVE,
                coord: GHOSTTY_POINT_COORD_EXACT,
                x: UInt32(size.columns - 1),
                y: UInt32(size.rows - 1)),
            rectangle: false)
        guard ghostty_surface_read_text(surface, selection, &text) else { return nil }
        defer { ghostty_surface_free_text(surface, &text) }
        guard let cText = text.text else { return "" }
        let raw = String(cString: cText)

        var lines = raw.split(separator: "\n", omittingEmptySubsequences: false).map { line -> Substring in
            var trimmed = line
            while let last = trimmed.last, last.isWhitespace {
                trimmed.removeLast()
            }
            return trimmed
        }
        while let last = lines.last, last.isEmpty {
            lines.removeLast()
        }
        guard !lines.isEmpty else { return "" }
        return lines.joined(separator: "\n") + "\n"
    }

    private func focusDidChange(_ focused: Bool) {
        guard let surface else { return }
        guard self.focused != focused else { return }
        self.focused = focused
        ghostty_surface_set_focus(surface, focused)
    }

    private func updateDisplayID() {
        guard let surface, let screen = window?.screen else { return }
        let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
        // vsync 用の CVDisplayLink がこの ID でディスプレイを選ぶ
        ghostty_surface_set_display_id(surface, number?.uint32Value ?? 0)
    }

    private func updateSurfaceSize() {
        guard let surface else { return }
        let scaledSize = convertToBacking(bounds.size)
        ghostty_surface_set_size(surface, UInt32(max(0, scaledSize.width)), UInt32(max(0, scaledSize.height)))
    }

    var cellSize: NSSize {
        guard let surface else { return .zero }
        let size = ghostty_surface_size(surface)
        return convertFromBacking(
            NSSize(
                width: Double(size.cell_width_px),
                height: Double(size.cell_height_px)))
    }

    @objc private func windowDidChangeScreen(_ notification: Notification) {
        guard let window, let object = notification.object as? NSWindow, window == object else { return }
        updateDisplayID()

        // 画面を移った直後はまだ backingScaleFactor が新しい画面のものになっていないことがあるので、一拍置いて取り直す
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                self?.viewDidChangeBackingProperties()
            }
        }
    }

    private(set) var scrollbar: (total: Int, offset: Int, len: Int)?

    func setScrollbar(total: Int, offset: Int, len: Int) {
        scrollbar = (total, offset, len)
    }

    // MARK: - Edit menu

    @IBAction func copy(_ sender: Any?) {
        guard let surface else { return }
        var text = ghostty_text_s()
        guard ghostty_surface_read_selection(surface, &text) else { return }
        defer { ghostty_surface_free_text(surface, &text) }
        guard let cText = text.text else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(String(cString: cText), forType: .string)
    }

    // binding の paste_from_clipboard は read_clipboard を通るので、コピーしたファイルをパスにする変換が効く。
    // kitty の paste events(mode 5522)では libghostty が要求を内容ではなく MIME の一覧に変える。ghostty_surface_paste_text ではどちらも効かない
    @IBAction func paste(_ sender: Any?) {
        sendBindingAction("paste_from_clipboard", warnOnFailure: true)
    }

    @IBAction override func selectAll(_ sender: Any?) {
        sendBindingAction("select_all", warnOnFailure: true)
    }

    @IBAction func find(_ sender: Any?) {
        sendBindingAction("start_search", warnOnFailure: true)
    }

    @IBAction func findNext(_ sender: Any?) {
        navigateSearch(.next)
    }

    @IBAction func findPrevious(_ sender: Any?) {
        navigateSearch(.previous)
    }

    @IBAction func selectionForFind(_ sender: Any?) {
        sendBindingAction("search_selection", warnOnFailure: false)
    }

    @IBAction func findHide(_ sender: Any?) {
        endSearch()
    }

    @discardableResult
    func sendBindingAction(_ action: String, warnOnFailure: Bool) -> Bool {
        guard let surface else { return false }
        let ok = ghostty_surface_binding_action(surface, action, UInt(action.lengthOfBytes(using: .utf8)))
        if !ok, warnOnFailure {
            logger.warning("action failed action=\(action, privacy: .public)")
        }
        return ok
    }

    // MARK: - NSView

    override func becomeFirstResponder() -> Bool {
        let result = super.becomeFirstResponder()
        if result { focusDidChange(true) }
        return result
    }

    override func resignFirstResponder() -> Bool {
        let result = super.resignFirstResponder()
        if result {
            focusDidChange(false)
            // 別の view に移ったあとの keyUp はこの view に届かないので、残すと次の正当な keyUp を捨ててしまう
            swallowedKeyCodes.removeAll()
            swallowsReturnRepeat = false
        }
        return result
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        updateSurfaceSize()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateDisplayID()
        viewDidChangeBackingProperties()
    }

    override func updateTrackingAreas() {
        for area in trackingAreas { removeTrackingArea(area) }
        addTrackingArea(
            NSTrackingArea(
                rect: bounds,
                options: [
                    .mouseEnteredAndExited,
                    .mouseMoved,
                    .inVisibleRect,
                    // フォーカスやキーウィンドウでなくてもマウスレポートを送り続けたい
                    .activeAlways,
                ],
                owner: self,
                userInfo: nil))
        super.updateTrackingAreas()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()

        // スケールは自前で解像度ごと合わせるので、compositor に layer を拡大縮小させない
        if let window {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer?.contentsScale = window.backingScaleFactor
            CATransaction.commit()
        }

        guard let surface else { return }
        guard bounds.width > 0, bounds.height > 0 else { return }

        let fbFrame = convertToBacking(bounds)
        let xScale = fbFrame.size.width / bounds.size.width
        let yScale = fbFrame.size.height / bounds.size.height
        ghostty_surface_set_content_scale(surface, Double(xScale), Double(yScale))

        updateSurfaceSize()
    }
}

/// ⌥⌘ を押しながらのペインのドラッグ。位置はウィンドウ座標
enum PaneDragEvent {
    case began(PaneID, NSPoint)
    case moved(NSPoint)
    case ended(NSPoint)
}
