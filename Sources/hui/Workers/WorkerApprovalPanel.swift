import AppKit
import HuiCore

/// アプリが後ろにあるときの最初のクリックも、前に出すだけで終わらせずボタンに届ける
private final class FirstMouseButton: NSButton {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// key にならないので、端末に打っている途中に出ても Return や Escape が答えになることはない。答えはクリックだけ
final class WorkerApprovalPanel: NSPanel {
    private static let width: CGFloat = 460
    private static let promptHeight: CGFloat = 220
    private static let padding: CGFloat = 16
    private static let labelWidth: CGFloat = 90
    /// 急に出たボタンを、別の所を押すつもりのクリックで押してしまわないよう、出てからこの間は許可を受けない
    private static let armDelay: Duration = .milliseconds(800)

    private let decide: @MainActor (Bool) -> Void
    private(set) var startButton: NSButton!
    private(set) var denyButton: NSButton!
    private(set) var promptView: NSTextView!
    private var armTask: Task<Void, Never>?

    init(prompt: WorkerPrompt, decide: @escaping @MainActor (Bool) -> Void) {
        self.decide = decide
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: Self.width, height: 400), styleMask: [.borderless],
            backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        hasShadow = true
        backgroundColor = .clear
        isOpaque = false
        appearance = NSAppearance(named: .darkAqua)

        let background = NSVisualEffectView()
        background.material = .popover
        background.state = .active
        background.wantsLayer = true
        background.layer?.cornerRadius = 10
        background.layer?.masksToBounds = true
        let stack = makeStack(prompt)
        stack.translatesAutoresizingMaskIntoConstraints = false
        background.addSubview(stack)
        NSLayoutConstraint.activate([
            background.widthAnchor.constraint(equalToConstant: Self.width),
            stack.leadingAnchor.constraint(equalTo: background.leadingAnchor, constant: Self.padding),
            stack.trailingAnchor.constraint(equalTo: background.trailingAnchor, constant: -Self.padding),
            stack.topAnchor.constraint(equalTo: background.topAnchor, constant: Self.padding),
            stack.bottomAnchor.constraint(equalTo: background.bottomAnchor, constant: -Self.padding),
        ])
        contentView = background
        setContentSize(background.fittingSize)

        armTask = Task { [weak self] in
            try? await Task.sleep(for: Self.armDelay)
            guard !Task.isCancelled else { return }
            self?.startButton.isEnabled = true
        }
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    override func close() {
        armTask?.cancel()
        super.close()
    }

    private func makeStack(_ prompt: WorkerPrompt) -> NSStackView {
        let heading = NSTextField(wrappingLabelWithString: prompt.message)
        heading.font = .boldSystemFont(ofSize: NSFont.systemFontSize)
        // 折り返す幅を渡さないと、fittingSize が 1 行ぶんの高さで測る
        heading.preferredMaxLayoutWidth = Self.width - Self.padding * 2

        let grid = NSGridView(
            views: prompt.rows.map { row in
                let label = NSTextField(labelWithString: row.label)
                label.textColor = .secondaryLabelColor
                // 長いパスも省略せずに折り返す。省いた所に何があるかを知らずに許可させない
                let value = NSTextField(wrappingLabelWithString: row.value)
                value.isSelectable = false
                value.lineBreakMode = .byCharWrapping
                value.preferredMaxLayoutWidth = Self.width - Self.padding * 2 - Self.labelWidth
                return [label, value]
            })
        grid.rowSpacing = 4
        grid.columnSpacing = 10
        grid.rowAlignment = .firstBaseline

        let promptHeading = NSTextField(labelWithString: prompt.promptHeading)
        promptHeading.textColor = .secondaryLabelColor
        let scroll = makePromptScrollView(prompt.visiblePrompt)

        let deny = FirstMouseButton(
            title: WorkerPrompt.denyButtonTitle, target: self, action: #selector(denyClicked(_:)))
        let start = FirstMouseButton(
            title: WorkerPrompt.startButtonTitle, target: self, action: #selector(startClicked(_:)))
        start.isEnabled = false
        denyButton = deny
        startButton = start
        let spacer = NSView()
        spacer.setContentHuggingPriority(NSLayoutConstraint.Priority(1), for: .horizontal)
        let buttons = NSStackView(views: [spacer, deny, start])

        let stack = NSStackView(views: [heading, grid, promptHeading, scroll, buttons])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        NSLayoutConstraint.activate([
            scroll.widthAnchor.constraint(equalTo: stack.widthAnchor),
            scroll.heightAnchor.constraint(equalToConstant: Self.promptHeight),
            grid.widthAnchor.constraint(equalTo: stack.widthAnchor),
            buttons.widthAnchor.constraint(equalTo: stack.widthAnchor),
        ])
        return stack
    }

    private func makePromptScrollView(_ text: String) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        scroll.autohidesScrollers = false
        // 続きがあることに気付けるよう、スクロールバーを隠さない
        scroll.scrollerStyle = .legacy
        // scrollableTextView() の documentView は NSTextView
        if let view = scroll.documentView as? NSTextView {
            view.isEditable = false
            view.isSelectable = false
            view.isRichText = false
            view.font = .monospacedSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
            view.textColor = .labelColor
            view.string = text
            promptView = view
        }
        return scroll
    }

    @objc private func denyClicked(_ sender: Any?) { decide(false) }
    @objc private func startClicked(_ sender: Any?) { decide(true) }
}
