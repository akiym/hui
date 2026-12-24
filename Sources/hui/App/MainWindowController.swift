import AppKit
import HuiCore
import SwiftUI

@MainActor
final class MainWindowController: NSWindowController, NSWindowDelegate {
    private let session: Session
    private let splitView = NSSplitView()
    private let sidebar: NSHostingView<SidebarView>
    private let tabBar: NSHostingView<TabBarView>
    private let paneArea: PaneAreaView
    let commandPalette: CommandPaletteController
    let workerApproval: WorkerApprovalController

    // フルスクリーンではタイトルバーが消えて contentLayoutGuide が変わるので、タブバーは作成時に測った定数高さで持つ
    private static func titlebarHeight(of window: NSWindow) -> CGFloat {
        let height = window.frame.height - window.contentLayoutRect.height
        return height > 0 ? height : 28
    }

    init(session: Session) {
        self.session = session
        paneArea = PaneAreaView(session: session)
        sidebar = NSHostingView(rootView: SidebarView(session: session))
        sidebar.frame = NSRect(x: 0, y: 0, width: 220, height: 800)
        tabBar = NSHostingView(rootView: TabBarView(session: session))
        // 大きさは NSSplitView と制約で決めるので、SwiftUI 側の内容サイズを制約として持ち込ませない
        sidebar.sizingOptions = []
        tabBar.sizingOptions = []
        // タイトルバーの位置に置くので、safe area に押し下げられないようにする
        tabBar.safeAreaRegions = []

        let contentRect = NSRect(x: 0, y: 0, width: 1200, height: 800)
        let window = NSWindow(
            contentRect: contentRect,
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        // ターミナルは ghostty 設定の黒背景なので、OS の外観がライトでもサイドバーやタブバーはダークに揃える
        window.appearance = NSAppearance(named: .darkAqua)
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.titlebarSeparatorStyle = .none
        window.minSize = NSSize(width: 480, height: 320)
        commandPalette = CommandPaletteController(session: session, mainWindow: window)
        workerApproval = WorkerApprovalController(session: session, mainWindow: window)
        super.init(window: window)
        let saved = session.windowFrame
        window.delegate = self
        let titlebarHeight = Self.titlebarHeight(of: window)

        let right = NSStackView(views: [tabBar, paneArea])
        right.orientation = .vertical
        right.alignment = .leading
        right.distribution = .fill
        right.spacing = 0
        right.frame = NSRect(x: 0, y: 0, width: 980, height: 800)
        NSLayoutConstraint.activate([
            tabBar.heightAnchor.constraint(equalToConstant: titlebarHeight),
            tabBar.widthAnchor.constraint(equalTo: right.widthAnchor),
            paneArea.widthAnchor.constraint(equalTo: right.widthAnchor),
        ])
        tabBar.setContentHuggingPriority(.required, for: .vertical)
        paneArea.setContentHuggingPriority(NSLayoutConstraint.Priority(1), for: .vertical)
        paneArea.setContentCompressionResistancePriority(NSLayoutConstraint.Priority(1), for: .vertical)

        splitView.frame = contentRect
        splitView.isVertical = true
        splitView.dividerStyle = .thin
        splitView.addArrangedSubview(sidebar)
        splitView.addArrangedSubview(right)
        // ウィンドウのリサイズではサイドバーの幅を保ち、ペイン領域側を伸縮させる
        splitView.setHoldingPriority(NSLayoutConstraint.Priority(260), forSubviewAt: 0)
        splitView.setHoldingPriority(NSLayoutConstraint.Priority(250), forSubviewAt: 1)
        window.contentView = splitView
        splitView.setPosition(220, ofDividerAt: 0)
        window.center()
        // 前回の位置と大きさに戻す。画面構成が変わっていれば AppKit が見える範囲に収める。
        // center() の移動通知で session 側の値が上書きされるので、先に取り出しておく
        if let saved {
            window.setFrame(from: saved)
        }
        // 保存が無いときも最初の保存形に今の位置を入れる
        noteFrame()

        session.window = window
        session.tabBarView = tabBar
        session.onStateChanged = { [weak self] in
            self?.stateChanged()
        }
        session.onCommandPalette = { [weak self] scope in
            self?.commandPalette.open(scope: scope)
        }
        session.refresh()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported for this controller")
    }

    private func stateChanged() {
        paneArea.reload()
        let state = session.state
        let ws = state.activeWorkspace
        window?.title = "\(session.name(of: ws)) · \(state.displayName(of: state.activeTab, in: ws))"
    }

    // MARK: - NSWindowDelegate

    // ウィンドウは 1 枚だけなので、閉じることはアプリの終了と同じ。ペインのプロセスは huid に残る
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        NSApp.terminate(nil)
        return false
    }

    func windowDidMove(_ notification: Notification) {
        noteFrame()
        commandPalette.relayout()
    }

    func windowDidResize(_ notification: Notification) {
        noteFrame()
        commandPalette.relayout()
        workerApproval.relayout()
    }

    func windowDidMiniaturize(_ notification: Notification) { commandPalette.close(reason: .resignedKey) }

    private func noteFrame() {
        guard let window else { return }
        session.windowFrameChanged(window.frameDescriptor)
    }

    func windowDidBecomeKey(_ notification: Notification) { session.setWindowFocused(true) }
    func windowDidResignKey(_ notification: Notification) { session.setWindowFocused(false) }
}
