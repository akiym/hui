import AppKit
import HuiCore
import SwiftUI

final class CommandPalettePanel: NSPanel {
    init(contentRect: NSRect) {
        super.init(
            contentRect: contentRect, styleMask: [.borderless, .fullSizeContentView], backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        hasShadow = true
        // 角丸と背景は SwiftUI 側で描くので、panel 自体は透明にして影を内容の形に落とす
        backgroundColor = .clear
        isOpaque = false
        isMovableByWindowBackground = false
        appearance = NSAppearance(named: .darkAqua)
    }

    // borderless は既定で key になれず、入力欄に打てない
    override var canBecomeKey: Bool { true }
}

private struct CommandPaletteChrome: View {
    let content: CommandPaletteView

    var body: some View {
        // hosting view を使い回すので、model ごとに identity を変えないと onAppear が再び走らず入力欄にフォーカスが入らない
        content
            .id(ObjectIdentifier(content.model))
            .background(.regularMaterial)
            .clipShape(RoundedRectangle(cornerRadius: 10))
    }
}

@MainActor
final class CommandPaletteController: NSObject, NSWindowDelegate {
    enum CloseReason { case escape, resignedKey, activated }

    private static let width: CGFloat = 520
    private static let topInset: CGFloat = 48
    private static let minHeight: CGFloat = 44

    private let session: Session
    private unowned let mainWindow: NSWindow
    private(set) var model: CommandPaletteModel?
    private(set) var panel: CommandPalettePanel?
    // sizeThatFits(in:) は NSHostingView には無く、controller にしかない
    private var hosting: NSHostingController<CommandPaletteChrome>?

    var isOpen: Bool { model != nil }

    init(session: Session, mainWindow: NSWindow) {
        self.session = session
        self.mainWindow = mainWindow
        super.init()
    }

    func open(scope: PaletteScope = .all) {
        guard !isOpen else { return }
        let model = CommandPaletteModel(scope: scope)
        self.model = model
        let root = CommandPaletteChrome(content: CommandPaletteView(session: session, model: model, actions: actions()))
        let panel: CommandPalettePanel
        let hosting: NSHostingController<CommandPaletteChrome>
        if let existingPanel = self.panel, let existingHosting = self.hosting {
            panel = existingPanel
            hosting = existingHosting
            hosting.rootView = root
        } else {
            panel = CommandPalettePanel(contentRect: NSRect(x: 0, y: 0, width: Self.width, height: Self.minHeight))
            hosting = NSHostingController(rootView: root)
            // 高さは relayout で sizeThatFits から決めるので、SwiftUI の内容サイズを panel の制約に持ち込ませない
            hosting.sizingOptions = []
            panel.contentView = hosting.view
            panel.delegate = self
            self.panel = panel
            self.hosting = hosting
        }
        relayout()
        mainWindow.addChildWindow(panel, ordered: .above)
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(hosting.view)
        // 端末 view に first responder を残すと、⌘E の keyUp や後続のキーが端末に届いてしまう
        mainWindow.makeFirstResponder(nil)
    }

    func activateSelection() {
        // close でフォーカスを動かす前に取る。クリックでの確定なら keyUp は来ない。keypad Enter もあるので keyCode ごと持つ
        let pressedKeyCode = NSApp.pressedKeyCode
        guard let item = model?.selected(in: session) else { return }
        close(reason: .activated)
        switch item.target {
        case .space(let id):
            session.selectWorkspace(id)
        case .agent(let ref):
            session.focus(ref.paneID)
        }
        // close の中で key にすると windowDidBecomeKey の syncFocus が移る前のペインに first responder を戻し、
        // その端末に focus-in/out が一瞬送られる。移ってから key にする
        mainWindow.makeKey()
        if let view = focusedSurfaceView(), mainWindow.firstResponder !== view {
            session.restoreFocus()
        }
        // 移った先の view が first responder になってから入れる。resignFirstResponder が集合を空にするので
        if let pressedKeyCode {
            focusedSurfaceView()?.swallowNextKeyUp(keyCode: pressedKeyCode)
        }
    }

    func close(reason: CloseReason) {
        guard isOpen, let panel else { return }
        // ⌘. の onExitCommand もあるので、Esc 固定ではなく押されたキーを飲み込む
        let pressedKeyCode = reason == .escape ? NSApp.pressedKeyCode : nil
        // orderOut で windowDidResignKey が再入するので、先に閉じた状態にしておく
        model = nil
        mainWindow.removeChildWindow(panel)
        panel.orderOut(nil)
        switch reason {
        case .escape:
            mainWindow.makeKey()
            restoreTerminalFocus()
        case .activated:
            break
        case .resignedKey:
            // 外のクリックなら AppKit が key を移し、⌘Tab なら別アプリが前に出ているので、main を key に戻さない
            restoreTerminalFocus()
        }
        if let pressedKeyCode {
            focusedSurfaceView()?.swallowNextKeyUp(keyCode: pressedKeyCode)
        }
    }

    func relayout() {
        guard isOpen, let panel, let hosting else { return }
        let fitting = hosting.sizeThatFits(in: NSSize(width: Self.width, height: .greatestFiniteMagnitude)).height
        let height = fitting > 0 ? fitting : Self.minHeight
        let windowFrame = mainWindow.frame
        let maxY = windowFrame.minY + mainWindow.contentLayoutRect.maxY - Self.topInset
        let frame = NSRect(x: windowFrame.midX - Self.width / 2, y: maxY - height, width: Self.width, height: height)
        panel.setFrame(frame, display: true)
    }

    // MARK: - NSWindowDelegate

    func windowDidResignKey(_ notification: Notification) {
        close(reason: .resignedKey)
    }

    // MARK: -

    private func actions() -> CommandPaletteActions {
        CommandPaletteActions(
            activate: { [weak self] in self?.activateSelection() },
            escape: { [weak self] in self?.close(reason: .escape) },
            // SwiftUI の更新中に同期で測ると更新前の内容で測ってしまう
            relayout: { [weak self] in DispatchQueue.main.async { self?.relayout() } })
    }

    private func focusedSurfaceView() -> SurfaceView? {
        session.surfaceView(for: session.state.activeTab.focusedPaneID)
    }

    private func restoreTerminalFocus() {
        session.restoreFocus()
    }
}
