import AppKit
import HuiCore
import HuiServer
import Observation
import os

private let logger = Logger(category: "session")

@MainActor
@Observable
final class Session: GhosttyAppDelegate {
    private(set) var state: SessionState
    let ghostty: GhosttyApp
    var config: Config
    let configDirectory: URL
    private(set) var copyModePane: PaneID? {
        didSet {
            if oldValue != copyModePane { changed() }
        }
    }
    /// 直近に移動した場所(⌘E のパレットの Recent)。apply のたびに今いる場所を先頭に寄せる
    private(set) var recentTargets = RecentTargets()

    @ObservationIgnored var onStateChanged: (() -> Void)?
    @ObservationIgnored var onSnapshotChanged: ((SessionSnapshot) -> Void)?
    @ObservationIgnored var onConfigReloaded: (() -> Void)?
    @ObservationIgnored var onConfigReloadFailed: ((ConfigError) -> Void)?
    /// 記録が変わったペイン。AgentMonitor がそのペインだけ判定し直すために受ける
    @ObservationIgnored var onProgramStatusChanged: ((PaneID) -> Void)?
    /// 状態が変わるたびに呼ばれる(ペインの増減だけではない)。AgentMonitor がタイマー無しでペインとフォーカスの変化に気付くために受ける
    @ObservationIgnored var onPanesChanged: (() -> Void)?
    @ObservationIgnored var onCommandPalette: ((PaletteScope) -> Void)?
    /// テストが差し替えて回数を数える
    @ObservationIgnored var beep: @MainActor () -> Void = { NSSound.beep() }
    @ObservationIgnored weak var window: NSWindow?
    /// nil なら確認を挟まず同期的に閉じる(テスト用)。本番は AppDelegate が CloseSpaceSheet を入れる
    @ObservationIgnored var askCloseSpace: (@MainActor (CloseSpacePrompt) async -> CloseSpaceAnswer)?
    @ObservationIgnored var closeSpaceQueue: [CloseSpaceRequest] = []
    @ObservationIgnored var closeSpacePromptActive = false
    /// ドラッグ中に留まっているタブバーの的。TabBarView が見て塗る(観測対象)
    var tabDropHover: TabDropTarget?
    /// TabBarView が報告する各的の矩形。SwiftUI の .global で、その基準は tabBarFrame(バー自身の .global の矩形)で打ち消す。観測対象にしない
    @ObservationIgnored var tabDropFrames: [TabDropTarget: CGRect] = [:]
    @ObservationIgnored var tabBarFrame: CGRect = .zero
    @ObservationIgnored weak var tabBarView: NSView?
    // KeyRouter が Session を強参照するので、所有は AppDelegate に任せて循環を避ける
    @ObservationIgnored weak var keyRouter: KeyRouter? {
        didSet {
            for view in views.values {
                view.keyRouter = keyRouter
            }
        }
    }

    @ObservationIgnored private var views: [PaneID: SurfaceView] = [:]
    // surface はウィンドウに入ってから作らないと backing scale が合わないので、view だけ先に作って保留しておく
    @ObservationIgnored private var pendingSurfaces: Set<PaneID> = []
    @ObservationIgnored private var changeScheduled = false
    // サイドバーは agent のタイトル更新のたびに描き直すので、描画のたびに .git を探して stat しないよう cwd ごとに残す
    @ObservationIgnored private var labelCache: [String: String] = [:]
    @ObservationIgnored private var windowFocused = false
    @ObservationIgnored private var lastSnapshot: SessionSnapshot?
    /// ウィンドウの frameDescriptor。起動時は保存形から受け取り、動かす・大きさを変えるたびにウィンドウ側が更新する
    @ObservationIgnored private(set) var windowFrame: String?
    @ObservationIgnored private var snapshotFlush: DispatchWorkItem?
    let attachment: SurfaceAttachment?
    @ObservationIgnored var huidPanes = HuidPaneRecords()
    /// この hui が起こしたワーカーのペインと、そこで動かすコマンド。保存しないので、huid が消えた後の開き直しは
    /// ふつうのシェルになり、ワーカーが勝手にもう一度走ることは無い
    @ObservationIgnored private var workerCommands: [PaneID: [String]] = [:]

    init(
        config: Config, configDirectory: URL, ghostty: GhosttyApp, state: SessionState, attachment: SurfaceAttachment?,
        windowFrame: String? = nil
    ) {
        self.config = config
        self.configDirectory = configDirectory
        self.ghostty = ghostty
        self.state = state
        self.attachment = attachment
        self.windowFrame = windowFrame
        ghostty.delegate = self
        for id in state.panes.keys {
            makeView(id)
        }
        subscribeToHuid()
    }

    func surfaceView(for pane: PaneID) -> SurfaceView? {
        views[pane]
    }

    /// タイトルや agent 状態の更新、分割やタブ操作では保存形が変わらないので、前回の通知から変わったときだけ知らせる。
    func flushSnapshot() {
        snapshotFlush?.cancel()
        snapshotFlush = nil
        let snapshot = SessionSnapshot(state: state, window: windowFrame)
        guard snapshot != lastSnapshot else { return }
        lastSnapshot = snapshot
        onSnapshotChanged?(snapshot)
    }

    /// ドラッグ中は移動・リサイズの通知が連続するので、落ち着いてから 1 回だけ保存する
    static let snapshotFlushDelay: DispatchTimeInterval = .milliseconds(300)

    func windowFrameChanged(_ descriptor: String) {
        guard descriptor != windowFrame else { return }
        windowFrame = descriptor
        scheduleSnapshotFlush()
    }

    private func scheduleSnapshotFlush() {
        snapshotFlush?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.flushSnapshot() }
        }
        snapshotFlush = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.snapshotFlushDelay, execute: work)
    }

    /// ウィンドウ側の準備ができたときに呼び、保留中の surface 作成とフォーカスの反映を行う。
    func refresh() {
        apply()
    }

    // MARK: - 操作

    func selectWorkspace(_ id: WorkspaceID) {
        state.selectWorkspace(id)
        apply()
    }

    func moveNode(_ node: SidebarNodeID, to parent: DirectoryID?, at index: Int) {
        state.moveNode(node, to: parent, at: index)
        changed()
    }

    @discardableResult
    func wrapInDirectory(_ space: WorkspaceID, name: String) -> DirectoryID? {
        let id = state.wrapInDirectory(space, name: name)
        changed()
        return id
    }

    @discardableResult
    func createDirectory(in parent: DirectoryID?, name: String) -> DirectoryID? {
        let id = state.createDirectory(in: parent, name: name)
        changed()
        return id
    }

    func renameDirectory(_ id: DirectoryID, name: String) {
        state.renameDirectory(id, name: name)
        changed()
    }

    func renameWorkspace(_ id: WorkspaceID, name: String) {
        state.renameWorkspace(id, name: name)
        changed()
    }

    func toggleDirectory(_ id: DirectoryID) {
        state.toggleDirectory(id)
        changed()
    }

    func dissolveDirectory(_ id: DirectoryID) {
        state.dissolveDirectory(id)
        changed()
    }

    func deleteDirectory(_ id: DirectoryID) {
        state.deleteDirectory(id)
        changed()
    }

    func moveTab(_ id: TabID, to index: Int) {
        state.moveTab(id, to: index)
        changed()
    }

    func selectTab(_ id: TabID) {
        state.selectTab(id)
        apply()
    }

    func setRatio(_ ratio: Double, at path: SplitPath) {
        state.setRatio(ratio, at: path)
        // ディバイダのドラッグ中は mouseDragged のたびに来る。保存はウィンドウの枠と同じく落ち着いてからにする
        changed(snapshot: .deferred)
    }

    func setPinned(_ pane: PaneID, _ pinned: Bool) {
        state.setPinned(pane, pinned)
        changed()
    }

    func updateAgent(_ pane: PaneID, _ info: AgentInfo?) {
        guard let current = state.panes[pane], current.agent != info else { return }
        state.setAgent(pane, info)
        changed()
    }

    func focus(_ pane: PaneID) {
        state.focusPane(pane)
        apply()
    }

    @discardableResult
    func dropPane(_ pane: PaneID, on target: PaneID, zone: PaneDropZone) -> Bool {
        guard state.dropPane(pane, on: target, zone: zone) else { return false }
        apply()
        return true
    }

    @discardableResult
    func movePaneToNewTab(_ pane: PaneID) -> Bool {
        guard state.movePaneToNewTab(pane) else { return false }
        apply()
        return true
    }

    /// 縦はタブバーの bounds に入っているかだけ見る。SwiftUI(左上原点)と AppKit で y の向きが違うので、的の y とは比べない
    func tabDropTarget(atWindowPoint point: NSPoint) -> TabDropTarget? {
        guard let tabBarView else { return nil }
        let local = tabBarView.convert(point, from: nil)
        guard tabBarView.bounds.contains(local) else { return nil }
        // .global がウィンドウ基準なら的の x はサイドバーの幅だけずれる。バー自身の .global の minX で打ち消す
        let x = local.x + tabBarFrame.minX
        return tabDropFrames.first { $0.value.minX <= x && x <= $0.value.maxX }?.key
    }

    func closePane(_ pane: PaneID) {
        guard state.panes[pane] != nil else { return }
        if askCloseSpace != nil, state.workspaceEmptied(byClosingPane: pane) != nil {
            enqueueCloseSpace(.pane(pane))
            return
        }
        apply(closed: state.closePane(pane))
    }

    func perform(_ action: Action) {
        switch action {
        case .copyMode:
            let id = state.activeTab.focusedPaneID
            guard views[id]?.enterCopyMode() == true else { return }
            keyRouter?.enterCopyMode()
            copyModePane = id
        case .newTab:
            state.newTab(in: state.activeWorkspaceID, cwd: newPaneCwd)
            apply()
        case .closeTab:
            let tab = state.activeTab.id
            if askCloseSpace != nil, state.workspaceEmptied(byClosingTab: tab) != nil {
                enqueueCloseSpace(.tab(tab))
                return
            }
            apply(closed: state.closeTab(tab))
        case .nextTab:
            state.nextTab()
            apply()
        case .previousTab:
            state.previousTab()
            apply()
        case .switchTab(let position):
            if state.selectTab(position: position) { apply() }
        case .swapPanePrevious:
            if state.swapPane(by: -1) { apply() }
        case .swapPaneNext:
            if state.swapPane(by: 1) { apply() }
        case .renameTab:
            renameActiveTab()
        case .splitVertical:
            split(axis: .horizontal)
        case .splitHorizontal:
            split(axis: .vertical)
        case .closePane:
            closePane(state.activeTab.focusedPaneID)
        case .focusPaneLeft:
            focusNeighbor(.left)
        case .focusPaneDown:
            focusNeighbor(.down)
        case .focusPaneUp:
            focusNeighbor(.up)
        case .focusPaneRight:
            focusNeighbor(.right)
        case .zoom:
            state.toggleZoom()
            apply()
        case .newWorkspace:
            state.newWorkspace(cwd: newPaneCwd)
            apply()
        case .renameWorkspace:
            renameActiveWorkspace()
        case .closeWorkspace:
            apply(closed: state.closeWorkspace(state.activeWorkspaceID))
        case .nextWorkspace:
            state.nextWorkspace()
            apply()
        case .previousWorkspace:
            state.previousWorkspace()
            apply()
        case .nextAgent:
            if state.nextAgent() != nil { apply() }
        case .previousAgent:
            if state.previousAgent() != nil { apply() }
        case .sendPrefix:
            break
        case .commandPalette:
            onCommandPalette?(.all)
        case .agentPalette:
            onCommandPalette?(.agents)
        case .notifyWhenDone:
            notifyWhenDone()
        case .command(let index):
            guard config.commands.indices.contains(index) else { return }
            CustomCommandRunner.run(config.commands[index].command, cwd: newPaneCwd)
        }
    }

    /// ワーカーを、頼んだペインの space のすぐ下の新しい space で起こす。フォーカスは動かさない。
    /// 名前欄などに入力中かもしれないので、フォーカスを戻す `apply()` は通さない
    func openWorker(command: [String], cwd: String, name: String, below requester: PaneID) -> PaneID? {
        guard attachment != nil, let pane = state.openWorkspace(below: requester, cwd: cwd, name: name) else {
            return nil
        }
        workerCommands[pane] = command
        makeView(pane)
        changed()
        return pane
    }

    func isWorker(_ pane: PaneID) -> Bool { workerCommands[pane] != nil }

    // MARK: - GhosttyAppDelegate

    func ghosttyDidRequestConfigReload() {
        reloadConfig()
    }

    /// Ghostty 設定は常に読み直し、config.toml は読めたときだけ差し替える。
    func reloadConfig() {
        // config.toml の成否に関わらず先に読み直す。Ghostty 設定だけ直したいときに config.toml の古いエラーで止まらないようにする
        ghostty.reloadConfig()
        let (loaded, error) = ConfigPaths.load(file: ConfigPaths.configFile(in: configDirectory))
        if error == nil {
            config = loaded
            onConfigReloaded?()
        }
        changed()
        if let error {
            logger.error("config reload failed: \(String(describing: error), privacy: .public)")
            onConfigReloadFailed?(error)
        }
    }

    // 以下は ghostty_app_tick の中から同期的に呼ばれる。tick の最中に view 階層や surface を触らないよう、
    // 反映は次のランループに回す

    func surface(_ paneID: PaneID, didSetTitle title: String) {
        guard let old = state.panes[paneID]?.title, !TerminalTitle.showsSame(old, title) else { return }
        state.updatePane(paneID) { $0.title = title }
        scheduleChanged()
    }

    func surface(_ paneID: PaneID, didSetPwd pwd: String) {
        state.updatePane(paneID) { $0.cwd = pwd }
        scheduleChanged()
    }

    /// huid から届いたペインの属性を入れる。続けて届く通知をまとめて 1 回で反映する
    func updatePane(_ pane: PaneID, _ body: (inout Pane) -> Void) {
        state.updatePane(pane, body)
        scheduleChanged()
    }

    func surfaceDidRequestClose(_ paneID: PaneID) {
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                self?.closePane(paneID)
            }
        }
    }

    func name(of ws: Workspace) -> String {
        ws.customName ?? derivedName(of: ws)
    }

    func derivedName(of ws: Workspace) -> String {
        let cwd = state.identityCwd(of: ws)
        if let cached = labelCache[cwd] { return cached }
        let label = WorkspaceLabel.make(cwd: cwd, home: NSHomeDirectory(), repoRoot: GitRepo.root(containing: cwd))
        labelCache[cwd] = label
        return label
    }

    // MARK: - 内部

    func closeSpaceTarget(_ request: CloseSpaceRequest, keepingWorkspace: Bool) {
        switch request {
        case .pane(let pane): apply(closed: state.closePane(pane, keepingWorkspace: keepingWorkspace))
        case .tab(let tab): apply(closed: state.closeTab(tab, keepingWorkspace: keepingWorkspace))
        }
    }

    private var newPaneCwd: String {
        let cwd = state.focusedPane.cwd
        return cwd.isEmpty ? state.activeWorkspace.cwd : cwd
    }

    private func split(axis: SplitAxis) {
        guard state.splitPane(state.activeTab.focusedPaneID, axis: axis, cwd: newPaneCwd) != nil else { return }
        apply()
    }

    private func focusNeighbor(_ direction: Direction) {
        let focusedView = views[state.activeTab.focusedPaneID]
        let size = focusedView?.superview?.bounds.size ?? CGSize(width: 1600, height: 1000)
        let bounds = HuiCore.Rect(x: 0, y: 0, width: Double(size.width), height: Double(size.height))
        let layout = Geometry.layout(state.activeTab.tree, in: bounds, dividerThickness: PaneAreaView.dividerThickness)
        guard state.focusNeighbor(direction, layout: layout) != nil else { return }
        apply()
    }

    private func renameActiveTab() {
        guard let window else { return }
        let tab = state.activeTab
        Task { [weak self] in
            let name = await NameSheet.run(in: window, title: "Tab Name", initial: tab.name ?? "")
            guard let self else { return }
            if let name {
                self.state.renameTab(tab.id, name: name)
            }
            self.apply()
        }
    }

    private func renameActiveWorkspace() {
        guard let window else { return }
        let ws = state.activeWorkspace
        Task { [weak self] in
            let name = await NameSheet.run(in: window, title: "Space Name", initial: ws.customName ?? "")
            guard let self else { return }
            if let name {
                self.state.renameWorkspace(ws.id, name: name)
            }
            self.apply()
        }
    }

    private func makeView(_ id: PaneID) {
        let view = SurfaceView(paneID: id, backgroundColor: ghostty.backgroundColor)
        view.delegate = self
        view.keyRouter = keyRouter
        view.onFocus = { [weak self] pane in
            self?.focus(pane)
        }
        // 既にフォーカスのあるペインでは apply() を回さない。SwiftUI の focus 通知は AppKit の first responder が
        // 移り切る前に来ることがあり、そこで syncFocus が走ると検索欄から端末へ奪い返してしまう
        view.onSearchBarFocus = { [weak self] pane in
            guard let self, state.activeTab.focusedPaneID != pane else { return }
            focus(pane)
        }
        views[id] = view
        pendingSurfaces.insert(id)
    }

    /// 構造の変更を反映する。SessionState は最後のタブを閉じると置き換えのペインを作るので、
    /// 閉じた ID の解放に加えて、view を持たないペインを差分で拾って作る。
    private func apply(closed: [PaneID] = []) {
        // フォーカスが別のペインに移ったあとも copy mode のキーを横取りし続けないため
        if let id = copyModePane, closed.contains(id) || state.activeTab.focusedPaneID != id {
            endCopyMode(viewClosed: closed.contains(id))
        }
        for id in closed {
            pendingSurfaces.remove(id)
            workerCommands[id] = nil
            guard let view = views.removeValue(forKey: id) else { continue }
            view.removeFromSuperview()
            // キー入力の処理中にそのペイン自身を閉じることがあるので、surface の解放はイベント処理が終わってから行う
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    view.close()
                }
            }
        }
        for id in state.panes.keys where views[id] == nil {
            makeView(id)
        }
        if let client = attachment?.client {
            for id in closed {
                huidPanes.forget(id)
                Task { try? await client.kill(id.uuid) }
            }
        }
        recentTargets.note(RecentTargets.current(of: state))
        changed()
        syncFocus()
    }

    func performCopyMode(_ command: CopyModeCommand) {
        guard let id = copyModePane, let view = views[id] else {
            endCopyMode()
            return
        }
        view.performCopyMode(command)
        if command == .copyAndExit || command == .cancel { endCopyMode() }
    }

    /// `viewClosed` は閉じる途中の surface へ preedit や scroll を送らないため
    func endCopyMode(viewClosed: Bool = false) {
        guard let id = copyModePane else { return }
        if !viewClosed { views[id]?.exitCopyMode() }
        keyRouter?.exitCopyMode()
        copyModePane = nil
    }

    private enum SnapshotTiming {
        case immediate
        case deferred
    }

    private func changed(snapshot: SnapshotTiming = .immediate) {
        onStateChanged?()
        onPanesChanged?()
        switch snapshot {
        case .immediate: flushSnapshot()
        case .deferred: scheduleSnapshotFlush()
        }
        attachPendingSurfaces()
    }

    private func scheduleChanged() {
        guard !changeScheduled else { return }
        changeScheduled = true
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.changeScheduled = false
                self.changed()
            }
        }
    }

    private func attachPendingSurfaces() {
        for id in pendingSurfaces {
            guard let view = views[id], view.window != nil else { continue }
            pendingSurfaces.remove(id)
            let cwd = state.panes[id]?.cwd ?? NSHomeDirectory()
            ghostty.makeSurface(
                for: view, cwd: cwd, attachment: surfaceAttachment(for: id, cwd: cwd), keepsAfterExit: isWorker(id))
            if view.surface == nil {
                logger.error("failed to create surface")
                continue
            }
            // 隠れているペインの surface は作った時点から描かせない(reload を待つと一度は描いてしまう)
            view.setOccluded(view.isHidden)
        }
    }

    private func surfaceAttachment(for id: PaneID, cwd: String) -> (environment: [String: String], command: String)? {
        guard let attachment else { return nil }
        // hui-attach は cwd が空だと接続情報ごと無効として扱う
        let environment = AttachEnvironment(
            socketPath: attachment.socket.path,
            pane: id.uuid,
            cwd: cwd.isEmpty ? NSHomeDirectory() : cwd,
            command: workerCommands[id] ?? config.shell.command,
            integration: isWorker(id) ? .none : config.shell.integration
        ).environmentVariables()
        return (environment, ShellQuote.single(attachment.attachExecutable.path))
    }

    func setWindowFocused(_ focused: Bool) {
        guard windowFocused != focused else { return }
        windowFocused = focused
        // サイドバーの名前欄や検索欄で打っている途中に他のアプリへ移って戻っても、端末に first responder を移して
        // 打ちかけの名前を確定させない。端末はキーを受けていないので、surface はフォーカス無しにしておく
        if window?.firstResponder is NSText {
            for view in views.values { view.setFocused(false) }
            return
        }
        syncFocus()
    }

    /// 端末以外(パレットなど)に移っていた first responder を、フォーカス中のペインへ戻す
    func restoreFocus() {
        syncFocus()
    }

    private func syncFocus() {
        let focusedID = state.activeTab.focusedPaneID
        for (id, view) in views where id != focusedID { view.setFocused(false) }
        guard let view = views[focusedID] else { return }
        let window = view.window
        let responder = window?.firstResponder as? NSView
        // 検索欄が入力を受けている間は端末に first responder を戻さず、surface もフォーカス無しのままにする
        if let bar = view.searchBar, let responder, responder.isDescendant(of: bar) {
            view.setFocused(false)
            return
        }
        // becomeFirstResponder は surface を focused にするので、key でない window ではその後で戻す
        if let window, window.firstResponder !== view { _ = window.makeFirstResponder(view) }
        view.setFocused(windowFocused)
    }
}
