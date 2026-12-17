import AppKit
import HuiCore
import SwiftUI

struct CommandPaletteActions {
    /// Return / クリック
    var activate: () -> Void
    /// Esc
    var escape: () -> Void
    /// 候補の数が変わって高さが変わった
    var relayout: () -> Void
}

struct CommandPaletteView: View {
    let session: Session
    @Bindable var model: CommandPaletteModel
    let actions: CommandPaletteActions
    @FocusState private var isFocused: Bool

    private static let rowHeight: CGFloat = 28
    private static let visibleRows: CGFloat = 10

    init(session: Session, model: CommandPaletteModel, actions: CommandPaletteActions) {
        self.session = session
        self.model = model
        self.actions = actions
    }

    var body: some View {
        let sections = model.sections(in: session)
        let items = sections.flatMap(\.items)
        let selectedTarget = items.isEmpty ? nil : items[model.selectedIndex(in: session)].target
        // 節見出しの有無でも高さが変わるので、合計ではなく節ごとの件数を見る
        let sectionCounts = sections.map(\.items.count)
        VStack(spacing: 0) {
            TextField(model.scope == .agents ? "Switch to agent" : "Switch to space or agent", text: $model.query)
                .textFieldStyle(.plain)
                .font(.title3)
                .padding(10)
                .focused($isFocused)
                .onExitCommand { actions.escape() }
                .onKeyPress(phases: [.down, .repeat]) { press in handleKey(press) }
            SwiftUI.Divider()
            list(sections, selectedTarget: selectedTarget)
        }
        // 出た直後は SwiftUI 側の focus 状態が追いついておらず、同期で true にしても効かない
        .onAppear {
            DispatchQueue.main.async { isFocused = true }
            // 開き直しは identity が変わるだけで onChange が初回に発火しないので、ここでも測り直す
            actions.relayout()
        }
        .onChange(of: sectionCounts) { actions.relayout() }
    }

    private func handleKey(_ press: SwiftUI.KeyPress) -> SwiftUI.KeyPress.Result {
        // 変換中の Return や候補窓の ↑↓ は IME のものなので、パレットで取らない
        if (NSApp.keyWindow?.firstResponder as? NSTextView)?.hasMarkedText() == true { return .ignored }
        // capsLock や矢印の numericPad / function は修飾として数えない
        let modifiers = press.modifiers.intersection([.shift, .control, .option, .command])
        if press.key == .downArrow {
            model.move(by: 1, in: session)
            return .handled
        }
        if press.key == .upArrow {
            model.move(by: -1, in: session)
            return .handled
        }
        if press.key == .return {
            // 長押しのリピートで確定を繰り返さない
            guard modifiers.isEmpty, press.phase == .down else { return .ignored }
            actions.activate()
            return .handled
        }
        // ⌃N / ⌃P は key が制御文字で来ることがあるので characters も見る
        if modifiers.contains(.control) {
            if press.key == "n" || press.characters == "\u{0e}" {
                model.move(by: 1, in: session)
                return .handled
            }
            if press.key == "p" || press.characters == "\u{10}" {
                model.move(by: -1, in: session)
                return .handled
            }
        }
        return .ignored
    }

    @ViewBuilder
    private func list(_ sections: [PaletteSection], selectedTarget: PaletteTarget?) -> some View {
        if sections.isEmpty {
            Text("No matches")
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(height: Self.rowHeight)
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    // 行の identity を添字にすると、query で添字の範囲がずれたとき古い space 行が Agents 側に残る。
                    // 候補は多くても数十なので lazy にせず、画面外の古い行も持たない
                    VStack(spacing: 0) {
                        ForEach(sections, id: \.title) { section in
                            sectionHeader(section.title)
                            ForEach(section.items, id: \.target) { item in
                                row(item, selectedTarget: selectedTarget)
                            }
                        }
                    }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 4)
                }
                .frame(maxHeight: Self.rowHeight * Self.visibleRows)
                .fixedSize(horizontal: false, vertical: true)
                .onChange(of: selectedTarget) { _, new in
                    if let new { proxy.scrollTo(new) }
                }
            }
        }
    }

    private func sectionHeader(_ title: String) -> some View {
        HStack {
            Text(title)
            Spacer(minLength: 0)
        }
        .font(.caption)
        .fontWeight(.semibold)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 6)
        .padding(.top, 4)
    }

    private func row(_ item: PaletteItem, selectedTarget: PaletteTarget?) -> some View {
        HStack(spacing: 6) {
            rowContent(item)
        }
        .padding(.horizontal, 6)
        .frame(height: Self.rowHeight)
        .background(SelectionHighlight(active: item.target == selectedTarget))
        .contentShape(Rectangle())
        .onTapGesture {
            model.selectedTarget = item.target
            actions.activate()
        }
        .id(item.target)
    }

    @ViewBuilder
    private func rowContent(_ item: PaletteItem) -> some View {
        let state = session.state
        switch item.target {
        case .space:
            Text(item.title)
                .bold()
                .lineLimit(1)
            Spacer(minLength: 0)
        case .agent(let ref):
            if let pane = state.panes[ref.paneID],
                let ws = state.workspace(ref.workspaceID),
                let tab = state.tab(ref.tabID)
            {
                AgentKindIcon(kind: pane.agent?.kind ?? .other)
                Text(item.title)
                    .lineLimit(1)
                Spacer(minLength: 0)
                Text(session.name(of: ws))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                TabTag(name: state.displayName(of: tab, in: ws))
                StateIcon(state: pane.agent?.state, failed: pane.agent?.failed ?? false)
            } else {
                Text(item.title)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
        }
    }
}
