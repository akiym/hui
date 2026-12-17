import AppKit
import Carbon.HIToolbox
import HuiCore

@MainActor
final class PaneAreaView: NSView {
    static let dividerThickness: Double = 1
    // 1pt のディバイダは掴みにくいので、周囲のこの幅までのクリックもディバイダで受ける
    private static let dividerGrabMargin: CGFloat = 3

    static let searchBarInset: CGFloat = 8

    private let session: Session
    private var dividers: [SplitPath: DividerView] = [:]
    private let copyCursor = CopyCursorView()
    private let copyBorder = CopyModeBorderView()
    private let dropHighlight = DropHighlightView()
    private var paneDrag: PaneDrag?
    private var escapeMonitor: Any?
    private var mouseMonitor: Any?
    private var springLoadWork: DispatchWorkItem?
    private var lastDragWindowPoint: NSPoint?
    // 取り消しに使った Esc の keyUp も端末に渡さない(キーの離しを報告させるプログラムに半端な Esc が届くため)
    private var swallowsEscapeUp = false

    init(session: Session) {
        self.session = session
        super.init(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        wantsLayer = true
        applyColors()
        copyCursor.isHidden = true
        addSubview(copyCursor)
        copyBorder.isHidden = true
        addSubview(copyBorder)
        dropHighlight.isHidden = true
        addSubview(dropHighlight)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported for this view")
    }

    // Geometry の座標系(左上原点、y 下向き)に揃える
    override var isFlipped: Bool { true }

    private func applyColors() {
        layer?.backgroundColor = session.ghostty.backgroundColor.cgColor
        copyCursor.color = session.ghostty.foregroundColor.withAlphaComponent(0.5)
        // DividerView は updateLayer でしか色を読まないので、既存のものは明示的に描き直させる
        for divider in dividers.values { divider.needsDisplay = true }
    }

    func reload() {
        applyColors()
        let visible = Set(visibleTree.panes)
        for case let view as SurfaceView in subviews where session.state.panes[view.paneID] == nil {
            view.removeFromSuperview()
        }
        // 表示していないペインの view も階層に残す。surface はウィンドウに入って初めて作られ、
        // 再接続とタイトル・cwd の追従は surface が要るので、外すと最初に表示されるまで何も始まらない
        for id in session.state.panes.keys {
            guard let view = session.surfaceView(for: id) else { continue }
            if view.superview !== self {
                addSubview(view, positioned: .below, relativeTo: copyCursor)
                view.onPaneDrag = { [weak self] event in
                    self?.handlePaneDrag(event)
                }
                // SurfaceView の deinit からも呼ばれるので self を強く捕まえない
                view.onSearchBarChanged = { [weak self] in
                    self?.layoutPanes()
                }
                view.onCopyCursorChanged = { [weak self] in
                    self?.layoutPanes()
                }
            }
            let shown = visible.contains(id)
            view.isHidden = !shown
            view.setOccluded(!shown)
        }
        // タブやズームが切り替わってもドラッグは続ける(タブ越しに落とすため)。掴んだペインが閉じられたか、
        // ワークスペースが変わって落とせる先が無くなったときだけ畳む。戻すべき元のタブも無いので戻さない
        if let drag = paneDrag,
            session.state.panes[drag.pane] == nil || session.state.activeWorkspaceID != drag.workspace
        {
            endPaneDrag()
        }
        layoutPanes()
        // キー操作でタブが切り替わってもマウスは動かないので、前のタブの強調が残らないよう今の位置で描き直す
        if let drag = paneDrag, drag.started, let location = lastDragWindowPoint {
            showDropHighlight(for: drag.pane, at: convert(location, from: nil))
            updateTabDropHover()
        }
    }

    override func layout() {
        super.layout()
        layoutPanes()
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        layoutPanes()
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard !isHidden else { return nil }
        let local = convert(point, from: superview)
        guard bounds.contains(local) else { return nil }
        let margin = Self.dividerGrabMargin
        for divider in dividers.values where divider.frame.insetBy(dx: -margin, dy: -margin).contains(local) {
            return divider
        }
        return super.hitTest(point)
    }

    // MARK: - ペインのドラッグ

    private struct PaneDrag {
        let pane: PaneID
        let sourceTab: TabID
        let workspace: WorkspaceID
        let start: NSPoint
        var started = false
        var springLoad = SpringLoad()
    }

    private static let dragThreshold: CGFloat = 4

    private func handlePaneDrag(_ event: PaneDragEvent) {
        switch event {
        case .began(let pane, let location):
            endPaneDrag()
            let state = session.state
            let tab = state.activeTab
            guard tab.zoomedPaneID == nil else { return }
            paneDrag = PaneDrag(
                pane: pane, sourceTab: tab.id, workspace: state.activeWorkspaceID, start: convert(location, from: nil))
            installMouseMonitor()
        case .moved(let location):
            guard var drag = paneDrag else { return }
            let point = convert(location, from: nil)
            if !drag.started {
                guard hypot(point.x - drag.start.x, point.y - drag.start.y) >= Self.dragThreshold else { return }
                drag.started = true
                paneDrag = drag
                beginPaneDrag()
            }
            // 他のペインの cursor rect に入ると戻されるので、動くたびに掛け直す
            NSCursor.closedHand.set()
            showDropHighlight(for: drag.pane, at: point)
            lastDragWindowPoint = location
            updateTabDropHover()
        case .ended(let location):
            guard let drag = paneDrag else { return }
            guard drag.started else {
                endPaneDrag()
                return
            }
            let dropped: Bool
            if tabDropTarget(for: drag.pane, atWindowPoint: location) == .newTab {
                dropped = session.movePaneToNewTab(drag.pane)
            } else if let target = dropTarget(for: drag.pane, at: convert(location, from: nil)) {
                dropped = session.dropPane(drag.pane, on: target.pane, zone: target.zone)
            } else {
                dropped = false
            }
            if dropped {
                endPaneDrag()
            } else {
                cancelPaneDrag()
            }
        }
    }

    // 掴んだペインの view はタブが切り替わると隠れ、mouseDragged / mouseUp が届き続けるとは限らないので、
    // .began からは monitor で追う。しきい値の判定もここから
    private func installMouseMonitor() {
        guard mouseMonitor == nil else { return }
        // leftMouseUp を取りこぼす(Mission Control・画面ロックなど)と、次の無関係な左ドラッグが残った paneDrag を動かして落としてしまうので、
        // 新しい mouseDown で取り消す。⌥⌘ の mouseDown も先にここを通るので、.began が始め直せる
        mouseMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp]) {
            [weak self] event in
            let location = event.locationInWindow
            let type = event.type
            MainActor.assumeIsolated {
                switch type {
                case .leftMouseDown:
                    if self?.paneDrag != nil { self?.cancelPaneDrag() }
                case .leftMouseUp:
                    self?.handlePaneDrag(.ended(location))
                default:
                    self?.handlePaneDrag(.moved(location))
                }
            }
            return event
        }
    }

    /// `+` はペインが 1 つのタブからだと切り出しても同じなので的にしない
    private func tabDropTarget(for pane: PaneID, atWindowPoint location: NSPoint) -> TabDropTarget? {
        let target = session.tabDropTarget(atWindowPoint: location)
        if target == .newTab, (session.state.tab(containing: pane)?.tree.panes.count ?? 0) <= 1 {
            return nil
        }
        return target
    }

    private func updateTabDropHover() {
        guard var drag = paneDrag, drag.started, let location = lastDragWindowPoint else { return }
        let hover = tabDropTarget(for: drag.pane, atWindowPoint: location)
        let before = drag.springLoad
        let next = drag.springLoad.update(
            hover: hover, activeTab: session.state.activeTab.id, now: ProcessInfo.processInfo.systemUptime)
        paneDrag = drag
        if drag.springLoad != before {
            springLoadWork?.cancel()
            springLoadWork = nil
            if drag.springLoad.pendingTab != nil {
                scheduleSpringLoad()
            }
        }
        if let next {
            session.selectTab(next)
        }
        guard paneDrag != nil else { return }
        // アクティブなタブは待たないので待ちの強調を出さない。切り替えた直後のタブもここで外れる
        let shown = hover == .tab(session.state.activeTab.id) ? nil : hover
        if session.tabDropHover != shown {
            session.tabDropHover = shown
        }
    }

    // マウスが止まっていると mouseDragged が来ないので、待ちの終わりに今の位置で判定し直す
    private func scheduleSpringLoad() {
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                self?.updateTabDropHover()
            }
        }
        springLoadWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + SpringLoad.delay, execute: work)
    }

    /// 切り替えだけが残らないように、タブが変わっていたら元のタブに戻す
    private func cancelPaneDrag() {
        guard let drag = paneDrag else { return }
        endPaneDrag()
        let state = session.state
        if state.activeTab.id != drag.sourceTab, state.tab(drag.sourceTab) != nil {
            session.selectTab(drag.sourceTab)
        }
    }

    private func beginPaneDrag() {
        NSCursor.closedHand.push()
        swallowsEscapeUp = false
        guard escapeMonitor == nil else { return }
        escapeMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { [weak self] event in
            let keyCode = event.keyCode
            let type = event.type
            let isRepeat = type == .keyDown && event.isARepeat
            let swallow = MainActor.assumeIsolated {
                self?.swallowsEscape(keyCode: keyCode, type: type, isRepeat: isRepeat) ?? false
            }
            return swallow ? nil : event
        }
    }

    private func swallowsEscape(keyCode: UInt16, type: NSEvent.EventType, isRepeat: Bool) -> Bool {
        guard keyCode == UInt16(kVK_Escape) else { return false }
        switch type {
        case .keyDown where paneDrag?.started == true:
            swallowsEscapeUp = true
            cancelPaneDrag()
            return true
        case .keyDown where swallowsEscapeUp && isRepeat:
            return true
        case .keyUp where swallowsEscapeUp:
            swallowsEscapeUp = false
            removeEscapeMonitorIfIdle()
            return true
        default:
            return false
        }
    }

    private func endPaneDrag() {
        if paneDrag?.started == true {
            NSCursor.pop()
        }
        paneDrag = nil
        lastDragWindowPoint = nil
        springLoadWork?.cancel()
        springLoadWork = nil
        if let monitor = mouseMonitor {
            NSEvent.removeMonitor(monitor)
            mouseMonitor = nil
        }
        if session.tabDropHover != nil {
            session.tabDropHover = nil
        }
        dropHighlight.isHidden = true
        removeEscapeMonitorIfIdle()
    }

    #if DEBUG
    func beginPaneDragForTesting(pane: PaneID, at windowPoint: NSPoint) {
        handlePaneDrag(.began(pane, windowPoint))
        handlePaneDrag(.moved(NSPoint(x: windowPoint.x + Self.dragThreshold * 2, y: windowPoint.y)))
    }

    func cancelPaneDragForTesting() {
        cancelPaneDrag()
    }
    #endif

    private func removeEscapeMonitorIfIdle() {
        guard paneDrag == nil, !swallowsEscapeUp, let monitor = escapeMonitor else { return }
        NSEvent.removeMonitor(monitor)
        escapeMonitor = nil
    }

    private func showDropHighlight(for pane: PaneID, at point: NSPoint) {
        guard let target = dropTarget(for: pane, at: point),
            let rect = session.state.dropPreview(
                pane, on: target.pane, zone: target.zone,
                in: HuiCore.Rect(layoutInArea(visibleTree).area), dividerThickness: Self.dividerThickness)
        else {
            dropHighlight.isHidden = true
            return
        }
        dropHighlight.frame = rect.cgRect
        dropHighlight.isHidden = false
    }

    /// 掴んだペインの上・ディバイダの上・領域の外・ズーム中のタブでは nil
    private func dropTarget(for pane: PaneID, at point: NSPoint) -> (pane: PaneID, zone: PaneDropZone)? {
        guard session.state.activeTab.zoomedPaneID == nil else { return nil }
        let (_, layout) = layoutInArea(visibleTree)
        for (id, rect) in layout.panes where id != pane && rect.cgRect.contains(point) {
            return (id, PaneDrop.zone(x: Double(point.x), y: Double(point.y), in: rect))
        }
        return nil
    }

    // MARK: - 内部

    private var visibleTree: SplitTree {
        Self.visibleTree(of: session.state.activeTab)
    }

    private static func visibleTree(of tab: Tab) -> SplitTree {
        if let zoomed = tab.zoomedPaneID {
            return .leaf(zoomed)
        }
        return tab.tree
    }

    private func layoutInArea(_ tree: SplitTree) -> (area: CGRect, layout: Layout) {
        let area = bounds
        return (area, Geometry.layout(tree, in: HuiCore.Rect(area), dividerThickness: Self.dividerThickness))
    }

    private func layoutPanes() {
        let tree = visibleTree
        let (area, layout) = layoutInArea(tree)

        // 隠れているペインにも自分のタブで表示されるときの大きさを与える。切り替えのたびにサイズが
        // 変わると SIGWINCH で描き直しが走り、裏で動く agent の出力幅も狂うため
        var frames: [PaneID: CGRect] = [:]
        for ws in session.state.workspaces {
            for tab in ws.tabs {
                let (_, tabLayout) = layoutInArea(Self.visibleTree(of: tab))
                for (id, rect) in tabLayout.panes { frames[id] = rect.cgRect }
            }
        }
        for (id, rect) in layout.panes { frames[id] = rect.cgRect }
        for id in session.state.panes.keys {
            guard let view = session.surfaceView(for: id), view.superview === self else { continue }
            let frame = frames[id] ?? area
            if view.frame != frame {
                view.frame = frame
            }
        }

        var used: Set<SplitPath> = []
        for divider in layout.dividers {
            used.insert(divider.path)
            let view: DividerView
            if let existing = dividers[divider.path] {
                view = existing
            } else {
                view = DividerView(divider: divider, session: session)
                dividers[divider.path] = view
                addSubview(view, positioned: .below, relativeTo: copyCursor)
            }
            view.divider = divider
            view.frame = divider.rect.cgRect
        }
        for path in dividers.keys where !used.contains(path) {
            dividers[path]?.removeFromSuperview()
            dividers[path] = nil
        }

        layoutSearchBars(frames: frames, visible: Set(layout.panes.keys))
        layoutCopyCursor(frames: frames, visible: Set(layout.panes.keys))
        layoutCopyBorder(frames: frames, visible: Set(layout.panes.keys))

        let segments = Geometry.focusedDividerSegments(of: session.state.activeTab.focusedPaneID, in: layout)
        for (path, view) in dividers {
            view.highlight = segments[path].map { $0.cgRect.offsetBy(dx: -view.frame.minX, dy: -view.frame.minY) }
        }
    }

    private func layoutCopyCursor(frames: [PaneID: CGRect], visible: Set<PaneID>) {
        guard let id = session.copyModePane, visible.contains(id),
            let pane = frames[id],
            let cell = session.surfaceView(for: id)?.copyCursorFrame
        else {
            copyCursor.isHidden = true
            return
        }
        copyCursor.frame = cell.offsetBy(dx: pane.minX, dy: pane.minY)
        copyCursor.isHidden = false
    }

    private func layoutCopyBorder(frames: [PaneID: CGRect], visible: Set<PaneID>) {
        guard let id = session.copyModePane, visible.contains(id), let rect = frames[id] else {
            copyBorder.isHidden = true
            return
        }
        if copyBorder.frame != rect {
            copyBorder.frame = rect
        }
        copyBorder.roundedCorners = windowCorners(touchedBy: rect)
        copyBorder.cornerRadius = Self.windowCornerRadius(of: window)
        copyBorder.isHidden = false
    }

    private func windowCorners(touchedBy rect: CGRect) -> CopyModeBorderView.Corners {
        guard let window, let content = window.contentView else { return [] }
        // ウィンドウ座標は flipped ではないので minY が下
        let pane = convert(rect, to: nil)
        let bounds = content.frame
        let tolerance: CGFloat = 1
        let left = abs(pane.minX - bounds.minX) < tolerance
        let right = abs(pane.maxX - bounds.maxX) < tolerance
        let bottom = abs(pane.minY - bounds.minY) < tolerance
        let top = abs(pane.maxY - bounds.maxY) < tolerance
        var corners: CopyModeBorderView.Corners = []
        if top && left { corners.insert(.topLeft) }
        if top && right { corners.insert(.topRight) }
        if bottom && left { corners.insert(.bottomLeft) }
        if bottom && right { corners.insert(.bottomRight) }
        return corners
    }

    /// 角丸の半径は公開 API が無いので private の `_cornerRadius` を読み、無ければ macOS 26 以降の
    /// ツールバー無しのウィンドウの見た目に合わせた値を使う
    private static func windowCornerRadius(of window: NSWindow?) -> CGFloat {
        guard let window, !window.styleMask.contains(.fullScreen) else { return 0 }
        if window.responds(to: Selector(("_cornerRadius"))),
            let radius = window.value(forKey: "_cornerRadius") as? CGFloat
        {
            return radius
        }
        return 16
    }

    // 検索バーを SurfaceView の subview にしないのは、Metal renderer が SurfaceView を layer-hosting にするため
    private func layoutSearchBars(frames: [PaneID: CGRect], visible: Set<PaneID>) {
        for id in session.state.panes.keys {
            guard let view = session.surfaceView(for: id), let bar = view.searchBar else { continue }
            guard visible.contains(id), let rect = frames[id], view.superview === self else {
                bar.isHidden = true
                continue
            }
            if bar.superview !== self {
                addSubview(bar, positioned: .above, relativeTo: copyCursor)
            }
            let size = bar.fittingSize
            let frame = CGRect(
                x: max(rect.minX + Self.searchBarInset, rect.maxX - Self.searchBarInset - size.width),
                y: rect.minY + Self.searchBarInset,
                width: size.width, height: size.height)
            if bar.frame != frame {
                bar.frame = frame
            }
            bar.isHidden = false
        }
        // 検索を閉じたペインのバーは owner.searchBar から外れている(owner が nil になるのは deinit 中だけ)
        for case let bar as SearchBarHostingView in subviews where bar.owner?.searchBar !== bar {
            bar.removeFromSuperview()
        }
    }

}

@MainActor
private final class DropHighlightView: NSView {
    init() {
        super.init(frame: .zero)
        wantsLayer = true
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported for this view")
    }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.3).cgColor
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }
}

extension HuiCore.Rect {
    init(_ rect: CGRect) {
        self.init(
            x: Double(rect.origin.x), y: Double(rect.origin.y),
            width: Double(rect.size.width), height: Double(rect.size.height))
    }

    var cgRect: CGRect {
        CGRect(x: x, y: y, width: width, height: height)
    }
}
