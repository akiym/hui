import AppKit
import HuiCore
import SwiftUI

// 状態の印と色は herdr の src/client/shell.rs から移植(Apache-2.0、NOTICE 参照)
struct StateIcon: View {
    let state: AgentState?
    var failed = false

    var body: some View {
        Text(symbol)
            .font(.system(.body, design: .monospaced))
            .foregroundStyle(color)
    }

    private var symbol: String {
        switch state {
        case .blocked, .working, .done: "●"
        case .idle: "○"
        case .unknown: "·"
        case nil: " "
        }
    }

    private var color: Color {
        switch state {
        case .blocked: .red
        case .working: .yellow
        case .done: failed ? .red : .teal
        case .idle: .green
        case .unknown, nil: .gray
        }
    }
}

/// タブの番号(名前があれば名前)の印。サイドバーでは左隣の経過時間と同じ文字色なので、薄い塗りのタグにして
/// タブだと分かるようにする。枠線にすると選択行の枠と二重になって詰まって見える。タブバーも同じ見た目で揃える
struct TabTag: View {
    let name: String

    var body: some View {
        Text(name)
            .font(.caption)
            .monospacedDigit()
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(RoundedRectangle(cornerRadius: 3).fill(Color.primary.opacity(0.1)))
    }
}

struct SidebarView: View {
    let session: Session

    private struct NodeDrag {
        let node: SidebarNodeID
        let target: SidebarDropTarget?
    }

    private enum EditCancel { case keep, dissolve, delete }

    private enum NameEdit {
        case space(WorkspaceID)
        case directory(DirectoryID, onCancel: EditCancel)

        var node: SidebarNodeID {
            switch self {
            case .space(let id): .space(id)
            case .directory(let id, _): .directory(id)
            }
        }
    }

    // 名前が決まる前に行として出す必要があるので、仮の名前で作ってから空欄で編集を始める
    private static let placeholderName = "Untitled"
    // ディレクトリ行のフォルダアイコンの枠と間隔(10 + 6)に合わせ、子の行の先頭を親のディレクトリ名の真下に揃える
    private static let indent: CGFloat = 16

    @State private var drag: NodeDrag?
    @State private var editing: NameEdit?
    // 落とす先はカーソルの y と各行の上下端を比べて決めるので、行の矩形を LazyVStack の座標で持つ
    @State private var rowFrames: [SidebarNodeID: CGRect] = [:]
    @State private var collapsed: Set<AgentGroupKind> = []
    @State private var expandedSpaces: Set<WorkspaceID> = []

    init(session: Session) {
        self.session = session
    }

    var body: some View {
        let state = session.state
        ZStack(alignment: .top) {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    // space の子の行の経過時間も Agents 節と同じ周期で更新するので、一覧全体を 1 つの TimelineView に入れる
                    TimelineView(.periodic(from: .now, by: 30)) { context in
                        VStack(alignment: .leading, spacing: 2) {
                            ForEach(state.sidebarRows, id: \.node) { row in
                                sidebarRow(row, state: state)
                                if case .space(let id) = row.node, expandedSpaces.contains(id) {
                                    ForEach(state.agentRefs(in: id), id: \.paneID) { ref in
                                        spaceAgentRow(ref, depth: row.depth + 1, state: state, now: context.date)
                                    }
                                }
                            }
                            SwiftUI.Divider()
                                .padding(.vertical, 4)
                            agentHeader
                            ForEach(state.agentGroups, id: \.kind) { group in
                                agentGroup(group, state: state, now: context.date)
                            }
                        }
                    }
                }
                .coordinateSpace(name: "sidebar")
                .overlay(alignment: .top) { insertionLine }
                .padding(6)
            }
            titlebarBand
        }
    }

    // 不透明に塗るのは、帯の下へ潜った行を透かさず、タブバーと一続きの面に見せるため。
    // 高さは safe area から取る。フルスクリーンでは 0 になって帯ごと消える。
    // ignoresSafeArea を GeometryReader の外に付けると、中から見た safeAreaInsets が 0 になって帯が出ない
    private var titlebarBand: some View {
        GeometryReader { proxy in
            VStack(spacing: 0) {
                Color(nsColor: .windowBackgroundColor)
                    .frame(height: proxy.safeAreaInsets.top)
                    .windowDragArea()
                Spacer(minLength: 0)
            }
            .ignoresSafeArea(edges: .top)
        }
    }

    @ViewBuilder
    private func sidebarRow(_ row: SidebarRow, state: SessionState) -> some View {
        switch row.node {
        case .space(let id):
            if let ws = state.workspace(id) {
                workspaceRow(ws, depth: row.depth, state: state)
            }
        case .directory(let id):
            if let dir = state.tree.directory(id) {
                directoryRow(dir, depth: row.depth, state: state)
            }
        }
    }

    private func toggleExpansion(_ id: WorkspaceID) {
        if expandedSpaces.contains(id) { expandedSpaces.remove(id) } else { expandedSpaces.insert(id) }
    }

    private func workspaceRow(_ ws: Workspace, depth: Int, state: SessionState) -> some View {
        let refs = state.agentRefs(in: ws.id)
        let hasAgents = !refs.isEmpty
        let expanded = hasAgents && expandedSpaces.contains(ws.id)
        let isEditing = editing?.node == .space(ws.id)
        let row = HStack(spacing: 6) {
            // 開閉の印を名前の左に置くと、展開できない大半の space で名前の前に空枠が残るので右端に寄せる
            if isEditing {
                // 空のまま確定すると名前の解除になるので、そのとき戻る名前を薄く見せておく
                InlineNameField(
                    initial: ws.customName ?? "",
                    placeholder: session.derivedName(of: ws),
                    onCommit: { finishEdit(.space(ws.id), name: $0) },
                    onCancel: { finishEdit(.space(ws.id), name: nil) },
                    onKeyExit: { session.restoreFocus() }
                )
            } else {
                Text(session.name(of: ws))
                    .fontWeight(.bold)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            if hasAgents {
                HStack(spacing: 3) {
                    Text("\(refs.count)")
                        .monospacedDigit()
                    Image(systemName: expanded ? "chevron.down" : "chevron.right")
                        .font(.caption2)
                        .frame(width: 10)
                }
                .foregroundStyle(.secondary)
                // 数と chevron の絵だけを当たりにすると押し損ねるので、当たりだけを行の上下の余白まで広げる。
                // 子のジェスチャーなので行本体の選択より先に拾う
                .padding(3)
                .contentShape(Rectangle())
                .onTapGesture {
                    toggleExpansion(ws.id)
                }
                .padding(-3)
            }
            if hasAgents {
                StateIcon(state: state.state(of: ws))
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
        .background(SelectionHighlight(active: ws.id == state.activeWorkspaceID))
        .contentShape(Rectangle())
        // ダブルクリックは TapGesture(count: 2) ではなく clickCount で見分ける。count: 2 を同じ行に付けると
        // (simultaneousGesture でも)SwiftUI がダブルクリック間隔だけシングルクリックの確定を待ち、
        // space の切り替えが agent 行より目に見えて遅れた。こちらはクリックごとに即座に呼ばれる
        .onTapGesture {
            // 名前欄の中のクリックで space を選ぶと、端末にフォーカスを取られて打ちかけのまま確定する
            guard !isEditing else { return }
            session.selectWorkspace(ws.id)
            if hasAgents, NSApp.currentEvent?.clickCount == 2 {
                toggleExpansion(ws.id)
            }
        }
        .contextMenu {
            Button("Rename") {
                guard !isEditing else { return }
                closeEdit()
                editing = .space(ws.id)
            }
            Button("Move to New Directory") {
                closeEdit()
                if let id = session.wrapInDirectory(ws.id, name: Self.placeholderName) {
                    editing = .directory(id, onCancel: .dissolve)
                }
            }
        }
        return draggableRow(row, node: .space(ws.id), depth: depth, state: state, editing: isEditing)
    }

    private func directoryRow(_ dir: SpaceDirectory, depth: Int, state: SessionState) -> some View {
        let isDropTarget = drag?.target == .into(dir.id)
        let editCancel: EditCancel? = if case .directory(dir.id, let onCancel) = editing { onCancel } else { nil }
        let row = HStack(spacing: 6) {
            // 塗りは中身が隠れている印、線だけは開いて中が見えている印。SF Symbols に開いた形のフォルダは無い
            Image(systemName: dir.collapsed ? "folder.fill" : "folder")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .frame(width: 10)
            if let editCancel {
                InlineNameField(
                    initial: editCancel == .keep ? dir.name : "",
                    onCommit: { finishEdit(.directory(dir.id, onCancel: editCancel), name: $0) },
                    onCancel: { finishEdit(.directory(dir.id, onCancel: editCancel), name: nil) },
                    onKeyExit: { session.restoreFocus() }
                )
            } else {
                Text(dir.name)
                    .fontWeight(.bold)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
        .background(
            RoundedRectangle(cornerRadius: 4)
                .fill(isDropTarget ? Color.accentColor.opacity(0.15) : Color.clear)
        )
        .contentShape(Rectangle())
        .onTapGesture {
            guard editCancel == nil else { return }
            session.toggleDirectory(dir.id)
        }
        .contextMenu {
            Button("Rename") {
                guard editCancel == nil else { return }
                closeEdit()
                editing = .directory(dir.id, onCancel: .keep)
            }
            Button("New Directory Inside") {
                closeEdit(keeping: .directory(dir.id))
                // 閉じたままだと新しい行が出ず、名前を編集できない
                if dir.collapsed { session.toggleDirectory(dir.id) }
                if let id = session.createDirectory(in: dir.id, name: Self.placeholderName) {
                    editing = .directory(id, onCancel: .delete)
                }
            }
            if !state.tree.children(of: dir.id).isEmpty {
                Button("Dissolve Directory") {
                    closeEdit(keeping: .directory(dir.id))
                    session.dissolveDirectory(dir.id)
                }
            } else {
                Button("Delete") {
                    closeEdit(keeping: .directory(dir.id))
                    session.deleteDirectory(dir.id)
                }
            }
        }
        return draggableRow(row, node: .directory(dir.id), depth: depth, state: state, editing: editCancel != nil)
    }

    // 別の行を右クリックしてもフォーカスは名前欄から外れないことが多く、前の名前欄は確定も取り消しもされないまま消える。
    // 打ちかけの文字はここから取れないので取り消しとして閉じ、仮の名前のディレクトリを残さない
    // 右クリックした行そのものが編集中なら、取り消すとその行(仮の名前のディレクトリ)が消えて続く操作の対象が無くなる
    private func closeEdit(keeping node: SidebarNodeID? = nil) {
        guard let editing else { return }
        if editing.node == node {
            self.editing = nil
        } else {
            finishEdit(editing, name: nil)
        }
    }

    private func finishEdit(_ edit: NameEdit, name: String?) {
        // 前の名前欄のフォーカス喪失が新しい編集を始めた後に届いても、新しい編集を消さない
        defer { if editing?.node == edit.node { editing = nil } }
        switch edit {
        case .space(let id):
            // 空は名前の解除で、cwd から付く名前に戻す
            if let name { session.renameWorkspace(id, name: name) }
        case .directory(let id, let onCancel):
            if let name, !name.isEmpty {
                session.renameDirectory(id, name: name)
                return
            }
            switch onCancel {
            case .keep:
                break
            case .dissolve:
                session.dissolveDirectory(id)
            case .delete:
                session.deleteDirectory(id)
            }
        }
    }

    // 字下げを一番外に当てるのは、強調の背景も深さに合わせて右へずらすため
    private func draggableRow(
        _ content: some View, node: SidebarNodeID, depth: Int, state: SessionState, editing: Bool
    ) -> some View {
        content
            .opacity(isDimmed(node, state: state) ? 0.5 : 1)
            .onGeometryChange(for: CGRect.self) {
                $0.frame(in: .named("sidebar"))
            } action: {
                rowFrames[node] = $0
            }
            // 編集中は名前欄の上でのドラッグを文字の選択に使うので、行を動かすジェスチャーを外す
            .gesture(dragGesture(for: node, state: state), including: editing ? .subviews : .all)
            .padding(.leading, CGFloat(depth) * Self.indent)
    }

    // ディレクトリを掴んだときは中身もまとめて動くので、子孫の行も一緒に薄くする
    private func isDimmed(_ node: SidebarNodeID, state: SessionState) -> Bool {
        guard let dragged = drag?.node else { return false }
        if node == dragged { return true }
        guard case .directory(let dir) = dragged else { return false }
        return state.tree.ancestors(of: node).contains(dir)
    }

    private func dragGesture(for node: SidebarNodeID, state: SessionState) -> some Gesture {
        DragGesture(minimumDistance: 4, coordinateSpace: .named("sidebar"))
            .onChanged { value in
                drag = NodeDrag(node: node, target: dropTarget(for: node, y: value.location.y, state: state))
            }
            .onEnded { value in
                defer { drag = nil }
                switch dropTarget(for: node, y: value.location.y, state: state) {
                case .gap(let parent, let index, _, _):
                    session.moveNode(node, to: parent, at: index)
                case .into(let dir):
                    session.moveNode(node, to: dir, at: Int.max)
                case nil:
                    break
                }
            }
    }

    private func dropTarget(for node: SidebarNodeID, y: CGFloat, state: SessionState) -> SidebarDropTarget? {
        SidebarDrop.target(rows: dropRows(state), dragging: node, y: Double(y), tree: state.tree)
    }

    private func dropRows(_ state: SessionState) -> [SidebarDropRow] {
        state.sidebarRows.compactMap { row in
            guard let frame = rowFrames[row.node] else { return nil }
            return SidebarDropRow(node: row.node, depth: row.depth, minY: Double(frame.minY), maxY: Double(frame.maxY))
        }
    }

    @ViewBuilder
    private var insertionLine: some View {
        if let target = drag?.target, case .gap(_, _, let depth, let lineY) = target {
            Rectangle()
                .fill(Color.accentColor)
                .frame(height: 2)
                .offset(y: CGFloat(lineY) - 1)
                .padding(.leading, CGFloat(depth) * Self.indent)
        }
    }

    private var agentHeader: some View {
        HStack(spacing: 6) {
            Text("Agents")
                .fontWeight(.bold)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
    }

    @ViewBuilder
    private func agentGroup(_ group: AgentGroup, state: SessionState, now: Date) -> some View {
        let isCollapsed = collapsed.contains(group.kind)
        HStack(spacing: 6) {
            Image(systemName: isCollapsed ? "chevron.right" : "chevron.down")
                .font(.caption2)
                .frame(width: 10)
            Text(groupTitle(group.kind))
            Text("\(group.refs.count)")
                .foregroundStyle(.secondary)
            Spacer(minLength: 0)
        }
        .font(.caption)
        .fontWeight(.semibold)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 6)
        .padding(.top, 4)
        .contentShape(Rectangle())
        .onTapGesture {
            if isCollapsed { collapsed.remove(group.kind) } else { collapsed.insert(group.kind) }
        }
        if !isCollapsed {
            ForEach(group.refs, id: \.paneID) { ref in
                agentRow(ref, state: state, now: now)
            }
        }
    }

    private func groupTitle(_ kind: AgentGroupKind) -> String {
        switch kind {
        case .pinned: "Pinned"
        case .needsYou: "Needs you"
        case .done: "Done"
        case .working: "Working"
        case .idle: "Idle"
        }
    }

    @ViewBuilder
    private func agentRow(_ ref: AgentRef, state: SessionState, now: Date) -> some View {
        if let pane = state.panes[ref.paneID],
            let ws = state.workspace(ref.workspaceID),
            let tab = state.tab(ref.tabID)
        {
            // セッション名はワークスペース名の隣では幅がまるで足りないので、2 行目に出す。状態は 1 行目の右端
            agentRowChrome(
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 6) {
                        if let kind = pane.agent?.kind {
                            AgentKindIcon(kind: kind)
                        }
                        Text(session.name(of: ws))
                            .lineLimit(1)
                        Spacer(minLength: 0)
                        agentRowTrailing(pane, tabName: state.displayName(of: tab, in: ws), now: now)
                    }
                    if let name = pane.agent.flatMap({ $0.label(paneTitle: pane.title) }) {
                        Text(name)
                            .foregroundStyle(Color(white: 0.6))
                            .lineLimit(1)
                    }
                }, pane: pane, state: state)
        }
    }

    /// 経過時間・タブ・状態。タブは右端で常に全部見せる
    @ViewBuilder
    private func agentRowTrailing(_ pane: Pane, tabName: String, now: Date) -> some View {
        if let since = pane.agent?.since {
            Text(ElapsedTime.label(now.timeIntervalSince(since)))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .fixedSize()
        }
        TabTag(name: tabName)
        StateIcon(state: pane.agent?.state, failed: pane.agent?.failed ?? false)
    }

    private func agentRowChrome(_ content: some View, pane: Pane, state: SessionState) -> some View {
        content
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(SelectionHighlight(active: pane.id == state.focusedPane.id))
            .contentShape(Rectangle())
            .onTapGesture {
                session.focus(pane.id)
            }
            .contextMenu {
                Button(pane.pinned ? "Unpin" : "Pin") {
                    session.setPinned(pane.id, !pane.pinned)
                }
            }
    }

    // space の子の行はドロップ先の判定に使わないので、draggableRow を通さず rowFrames にも載せない。
    // space は親の行で分かるので、名前の代わりにセッション名を出して 1 行に収める
    @ViewBuilder
    private func spaceAgentRow(_ ref: AgentRef, depth: Int, state: SessionState, now: Date) -> some View {
        if let pane = state.panes[ref.paneID],
            let ws = state.workspace(ref.workspaceID),
            let tab = state.tab(ref.tabID)
        {
            agentRowChrome(
                HStack(spacing: 6) {
                    if let kind = pane.agent?.kind {
                        AgentKindIcon(kind: kind)
                    }
                    if let name = pane.agent.flatMap({ $0.label(paneTitle: pane.title) }) {
                        Text(name)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    agentRowTrailing(pane, tabName: state.displayName(of: tab, in: ws), now: now)
                }, pane: pane, state: state
            )
            .opacity(isDimmed(.space(ref.workspaceID), state: state) ? 0.5 : 1)
            .padding(.leading, CGFloat(depth) * Self.indent)
        }
    }
}
