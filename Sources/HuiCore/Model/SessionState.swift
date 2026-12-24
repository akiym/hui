import Foundation

public struct AgentRef: Hashable, Sendable {
    public let workspaceID: WorkspaceID
    public let tabID: TabID
    public let paneID: PaneID

    public init(workspaceID: WorkspaceID, tabID: TabID, paneID: PaneID) {
        self.workspaceID = workspaceID
        self.tabID = tabID
        self.paneID = paneID
    }
}

/// ワークスペース・タブ・ペインの純粋な状態。surface の生成・破棄は呼び出し側が、
/// 各変更が返す PaneID を元に行う。
public struct SessionState: Equatable, Sendable {
    public private(set) var workspaces: [Workspace]
    public private(set) var tree: SpaceTree
    public private(set) var panes: [PaneID: Pane]
    public private(set) var activeWorkspaceID: WorkspaceID
    private var lastAgentStop = LastAgentStop()

    /// next / previous で最後に着いた一覧の位置。終わったコマンドの行は見ると消えるので、
    /// 着いたペインが一覧から外れても、そこを起点に次へ進めるよう覚える。状態の同一性には含めない
    private struct LastAgentStop: Equatable, Sendable {
        var pane: PaneID?
        var index = 0
        static func == (_: Self, _: Self) -> Bool { true }
    }

    public init(initialCwd: String) {
        let pane = Pane(id: PaneID(), cwd: initialCwd)
        let ws = Workspace(cwd: initialCwd, tab: Tab(pane: pane.id))
        workspaces = [ws]
        tree = SpaceTree(spaces: [ws.id])
        panes = [pane.id: pane]
        activeWorkspaceID = ws.id
    }

    /// 保存された構成(タブ・分割・ペイン ID)を復元する。矛盾したタブは、ワークスペースの cwd の
    /// 新しいペイン 1 つに置き換える(名前は残す)。
    public init?(restoring snapshot: SessionSnapshot) {
        guard !snapshot.workspaces.isEmpty else { return nil }
        var workspaces: [Workspace] = []
        var panes: [PaneID: Pane] = [:]
        var used = Set<UUID>()

        func fresh(name: String?, cwd: String) -> Tab {
            let id = PaneID()
            panes[id] = Pane(id: id, cwd: cwd)
            return Tab(name: name, tree: .leaf(id), focusedPaneID: id, zoomedPaneID: nil)
        }

        func restore(_ saved: WorkspaceSnapshot) -> WorkspaceID {
            var tabs: [Tab] = []
            for savedTab in saved.tabs {
                let uuids = savedTab.tree.panes
                let valid =
                    Set(uuids).count == uuids.count
                    && uuids.allSatisfy { snapshot.panes[$0.uuidString] != nil && !used.contains($0) }
                    && uuids.contains(savedTab.focused)
                    && savedTab.zoomed.map(uuids.contains) ?? true
                guard valid else {
                    tabs.append(fresh(name: savedTab.name, cwd: saved.cwd))
                    continue
                }
                used.formUnion(uuids)
                for uuid in uuids {
                    let id = PaneID(uuid: uuid)
                    let saved = snapshot.panes[uuid.uuidString]!
                    var pane = Pane(id: id, cwd: saved.cwd)
                    pane.pinned = saved.pinned ?? false
                    panes[id] = pane
                }
                tabs.append(
                    Tab(
                        name: savedTab.name, tree: savedTab.tree.splitTree,
                        focusedPaneID: PaneID(uuid: savedTab.focused),
                        zoomedPaneID: savedTab.zoomed.map { PaneID(uuid: $0) }))
            }
            if tabs.isEmpty { tabs.append(fresh(name: nil, cwd: saved.cwd)) }
            let activeTab = tabs.indices.contains(saved.activeTab) ? saved.activeTab : 0
            let workspace = Workspace(
                cwd: saved.cwd, tabs: tabs, activeTabID: tabs[activeTab].id, customName: saved.customName)
            workspaces.append(workspace)
            return workspace.id
        }

        func node(_ item: SidebarItemSnapshot) -> SidebarNode {
            switch item {
            case .space(let saved):
                return .space(restore(saved))
            case .directory(let name, let collapsed, let items):
                return .directory(
                    SpaceDirectory(name: name.isEmpty ? "Untitled" : name, collapsed: collapsed),
                    children: items.map(node))
            }
        }
        let nodes = snapshot.items.map(node)
        let active = workspaces.indices.contains(snapshot.activeIndex) ? snapshot.activeIndex : 0
        self.workspaces = workspaces
        tree = SpaceTree(nodes: nodes)
        self.panes = panes
        activeWorkspaceID = workspaces[active].id
    }

    // MARK: - 参照

    // 以下の force unwrap は「ワークスペース・タブ・ペインは常に 1 つ以上あり、
    // active/focused の ID は必ず実在する」という不変条件に依存している。

    public var activeWorkspace: Workspace {
        workspaces[activeWorkspaceIndex]
    }

    public var activeTab: Tab {
        let ws = activeWorkspace
        return ws.tabs.first { $0.id == ws.activeTabID }!
    }

    public var focusedPane: Pane {
        panes[activeTab.focusedPaneID]!
    }

    public func workspace(_ id: WorkspaceID) -> Workspace? {
        workspaces.first { $0.id == id }
    }

    public func tab(_ id: TabID) -> Tab? {
        location(ofTab: id).map { workspaces[$0.ws].tabs[$0.tab] }
    }

    public func tab(containing pane: PaneID) -> Tab? {
        location(ofPane: pane).map { workspaces[$0.ws].tabs[$0.tab] }
    }

    public func workspace(containing pane: PaneID) -> Workspace? {
        location(ofPane: pane).map { workspaces[$0.ws] }
    }

    /// ワークスペース名の元になる cwd。最初のタブの左上ペインの現在の cwd、無ければ作成時の cwd。
    public func identityCwd(of ws: Workspace) -> String {
        let cwd = ws.tabs.first?.tree.panes.first.flatMap { panes[$0]?.cwd } ?? ""
        return cwd.isEmpty ? ws.cwd : cwd
    }

    public func displayName(of tab: Tab, in ws: Workspace) -> String {
        if let name = tab.name { return name }
        let position = ws.tabs.firstIndex { $0.id == tab.id } ?? 0
        return String(position + 1)
    }

    public func processLabel(of tab: Tab) -> String? {
        guard let pane = panes[tab.focusedPaneID] else { return nil }
        let label: String?
        if let agent = pane.agent {
            label = agent.kind != .other ? agent.kind.rawValue : (agent.app ?? pane.processName)
        } else {
            label = pane.processName
        }
        return label?.isEmpty == false ? label : nil
    }

    public func state(of tab: Tab) -> AgentState? {
        tab.tree.panes.compactMap { panes[$0]?.agent?.state }.max()
    }

    public func state(of ws: Workspace) -> AgentState? {
        ws.tabs.compactMap { state(of: $0) }.max()
    }

    public var agentRefs: [AgentRef] {
        workspaces.flatMap { agentRefs(in: $0.id) }
    }

    public func agentRefs(in wsID: WorkspaceID) -> [AgentRef] {
        guard let ws = workspace(wsID) else { return [] }
        return ws.tabs.flatMap { tab in
            tab.tree.panes
                .filter { panes[$0]?.agent != nil }
                .map { AgentRef(workspaceID: ws.id, tabID: tab.id, paneID: $0) }
        }
    }

    // MARK: - ワークスペース

    public var sidebarRows: [SidebarRow] { tree.rows }

    public func isVisible(_ id: WorkspaceID) -> Bool {
        tree.isVisible(id)
    }

    @discardableResult
    public mutating func newWorkspace(cwd: String) -> PaneID {
        let pane = makePane(cwd: cwd)
        let ws = Workspace(cwd: cwd, tab: Tab(pane: pane))
        tree.insertSpace(ws.id, in: tree.parent(of: .space(activeWorkspaceID)), at: Int.max)
        workspaces.append(ws)
        syncWorkspaceOrder()
        activate(ws.id)
        return pane
    }

    /// `neighbor` のある space のすぐ下に、同じディレクトリの中で space を作る。見ている space は変えない
    public mutating func openWorkspace(below neighbor: PaneID, cwd: String, name: String) -> PaneID? {
        guard let origin = workspace(containing: neighbor)?.id else { return nil }
        let parent = tree.parent(of: .space(origin))
        let index = tree.children(of: parent).firstIndex(of: .space(origin)).map { $0 + 1 } ?? Int.max
        let pane = makePane(cwd: cwd)
        var ws = Workspace(cwd: cwd, tab: Tab(pane: pane))
        ws.customName = name
        tree.insertSpace(ws.id, in: parent, at: index)
        workspaces.append(ws)
        syncWorkspaceOrder()
        return pane
    }

    @discardableResult
    public mutating func closeWorkspace(_ id: WorkspaceID) -> [PaneID] {
        guard workspaces.count > 1, let index = workspaces.firstIndex(where: { $0.id == id }) else { return [] }
        let removed = workspaces.remove(at: index)
        tree.removeSpace(id)
        let closed = removed.tabs.flatMap(\.tree.panes)
        for pane in closed { panes[pane] = nil }
        if activeWorkspaceID == id {
            activate(workspaces[min(index, workspaces.count - 1)].id)
        }
        return closed
    }

    /// 空文字は名前の解除として扱い、cwd から導く名前に戻す。
    public mutating func renameWorkspace(_ id: WorkspaceID, name: String) {
        guard let index = workspaces.firstIndex(where: { $0.id == id }) else { return }
        workspaces[index].customName = name.isEmpty ? nil : name
    }

    public mutating func selectWorkspace(_ id: WorkspaceID) {
        guard workspaces.contains(where: { $0.id == id }) else { return }
        activate(id)
    }

    public mutating func nextWorkspace() {
        shiftWorkspace(by: 1)
    }

    public mutating func previousWorkspace() {
        shiftWorkspace(by: -1)
    }

    // MARK: - ディレクトリ

    @discardableResult
    public mutating func wrapInDirectory(_ space: WorkspaceID, name: String) -> DirectoryID? {
        guard tree.contains(.space(space)) else { return nil }
        let directory = SpaceDirectory(name: name)
        tree.wrap(space, in: directory)
        syncWorkspaceOrder()
        return directory.id
    }

    @discardableResult
    public mutating func createDirectory(in parent: DirectoryID?, name: String) -> DirectoryID? {
        if let parent, tree.directory(parent) == nil { return nil }
        let directory = SpaceDirectory(name: name)
        tree.createDirectory(directory, in: parent)
        return directory.id
    }

    public mutating func renameDirectory(_ id: DirectoryID, name: String) {
        tree.rename(id, to: name)
    }

    public mutating func toggleDirectory(_ id: DirectoryID) {
        tree.toggle(id)
    }

    public mutating func dissolveDirectory(_ id: DirectoryID) {
        tree.dissolve(id)
        syncWorkspaceOrder()
    }

    public mutating func deleteDirectory(_ id: DirectoryID) {
        tree.delete(id)
    }

    /// `index` は並び替え後の位置。範囲外は端に寄せ、未知の ID や自分の子孫への移動は無視する。
    public mutating func moveNode(_ node: SidebarNodeID, to parent: DirectoryID?, at index: Int) {
        if tree.move(node, to: parent, at: index) { syncWorkspaceOrder() }
    }

    // MARK: - タブ

    @discardableResult
    public mutating func newTab(in wsID: WorkspaceID, cwd: String) -> PaneID {
        let wi = workspaces.firstIndex { $0.id == wsID } ?? activeWorkspaceIndex
        let pane = makePane(cwd: cwd)
        let tab = Tab(pane: pane)
        workspaces[wi].tabs.append(tab)
        workspaces[wi].activeTabID = tab.id
        activate(workspaces[wi].id)
        return pane
    }

    /// 閉じると space ごと消える(最後のタブで、かつ他に space がある)ときのその space。
    public func workspaceEmptied(byClosingTab tab: TabID) -> WorkspaceID? {
        guard let loc = location(ofTab: tab) else { return nil }
        let ws = workspaces[loc.ws]
        return ws.tabs.count == 1 && workspaces.count > 1 ? ws.id : nil
    }

    public func workspaceEmptied(byClosingPane pane: PaneID) -> WorkspaceID? {
        guard let loc = location(ofPane: pane) else { return nil }
        let tab = workspaces[loc.ws].tabs[loc.tab]
        guard case .leaf = tab.tree else { return nil }
        return workspaceEmptied(byClosingTab: tab.id)
    }

    @discardableResult
    public mutating func closeTab(_ id: TabID, keepingWorkspace: Bool = false) -> [PaneID] {
        guard let loc = location(ofTab: id) else { return [] }
        let ws = workspaces[loc.ws]
        if ws.tabs.count == 1 {
            if workspaces.count > 1 && !keepingWorkspace { return closeWorkspace(ws.id) }
            // タブ 0 個の状態を作らないよう、先に置き換え先を作ってから古いタブを外す
            newTab(in: ws.id, cwd: ws.cwd)
            return removeTab(id)
        }
        return removeTab(id)
    }

    public mutating func selectTab(_ id: TabID) {
        guard let loc = location(ofTab: id) else { return }
        workspaces[loc.ws].activeTabID = id
        activate(workspaces[loc.ws].id)
    }

    @discardableResult
    public mutating func selectTab(position: Int) -> Bool {
        let tabs = activeWorkspace.tabs
        guard position >= 1, position <= tabs.count else { return false }
        selectTab(tabs[position - 1].id)
        return true
    }

    public mutating func nextTab() {
        shiftTab(by: 1)
    }

    public mutating func previousTab() {
        shiftTab(by: -1)
    }

    /// 空文字は名前の解除として扱い、位置ベースの表示名に戻す。
    public mutating func renameTab(_ id: TabID, name: String) {
        guard let loc = location(ofTab: id) else { return }
        updateTab(at: loc) { $0.name = name.isEmpty ? nil : name }
    }

    /// `index` はそのワークスペース内での並び替え後の位置。範囲外は端に寄せ、未知の ID は無視する。
    public mutating func moveTab(_ id: TabID, to index: Int) {
        guard let loc = location(ofTab: id) else { return }
        let tab = workspaces[loc.ws].tabs.remove(at: loc.tab)
        workspaces[loc.ws].tabs.insert(tab, at: min(max(index, 0), workspaces[loc.ws].tabs.count))
    }

    // MARK: - ペイン

    @discardableResult
    public mutating func splitPane(_ pane: PaneID, axis: SplitAxis, cwd: String) -> PaneID? {
        guard let loc = location(ofPane: pane) else { return nil }
        let newID = PaneID()
        guard let tree = workspaces[loc.ws].tabs[loc.tab].tree.inserting(newID, splitting: pane, axis: axis) else {
            return nil
        }
        panes[newID] = Pane(id: newID, cwd: cwd)
        updateTab(at: loc) {
            $0.tree = tree
            $0.zoomedPaneID = nil
        }
        focusPane(newID)
        return newID
    }

    @discardableResult
    public mutating func closePane(_ pane: PaneID, keepingWorkspace: Bool = false) -> [PaneID] {
        guard let loc = location(ofPane: pane) else { return [] }
        let tab = workspaces[loc.ws].tabs[loc.tab]
        guard let remaining = tab.tree.removing(pane) else {
            return closeTab(tab.id, keepingWorkspace: keepingWorkspace)
        }

        detach(pane, leaving: remaining, at: loc)
        panes[pane] = nil
        return [pane]
    }

    public mutating func focusPane(_ pane: PaneID) {
        guard let loc = location(ofPane: pane) else { return }
        activate(workspaces[loc.ws].id)
        workspaces[loc.ws].activeTabID = workspaces[loc.ws].tabs[loc.tab].id
        updateTab(at: loc) {
            $0.focus(pane)
            if let zoomed = $0.zoomedPaneID, zoomed != pane { $0.zoomedPaneID = nil }
        }
    }

    @discardableResult
    public mutating func focusNeighbor(_ direction: Direction, layout: Layout) -> PaneID? {
        let tab = activeTab
        guard
            let target = Geometry.neighbor(
                of: tab.focusedPaneID, direction: direction, in: layout, recent: tab.focusHistory),
            tab.tree.contains(target)
        else { return nil }
        focusPane(target)
        return target
    }

    /// 左上からの並びで offset 個先のペインと位置を入れ替える。端ではラップし、フォーカスは同じペインに残る。
    @discardableResult
    public mutating func swapPane(by offset: Int) -> Bool {
        let tab = activeTab
        let panes = tab.tree.panes
        guard panes.count >= 2, let i = panes.firstIndex(of: tab.focusedPaneID) else { return false }
        let target = panes[(i + offset).wrapped(to: panes.count)]
        updateTab(at: activeIndices) {
            $0.tree = tab.tree.swapping(tab.focusedPaneID, target)
            $0.zoomedPaneID = nil
        }
        return true
    }

    public mutating func toggleZoom() {
        updateTab(at: activeIndices) { $0.zoomedPaneID = $0.zoomedPaneID == nil ? $0.focusedPaneID : nil }
    }

    public mutating func setRatio(_ ratio: Double, at path: SplitPath) {
        updateTab(at: activeIndices) { $0.tree = $0.tree.settingRatio(ratio, at: path) }
    }

    public mutating func updatePane(_ id: PaneID, _ body: (inout Pane) -> Void) {
        guard var pane = panes[id] else { return }
        body(&pane)
        panes[id] = pane
    }

    public mutating func setPinned(_ pane: PaneID, _ pinned: Bool) {
        updatePane(pane) { $0.pinned = pinned }
    }

    /// agent を入れ替える。nil でない値から nil になったらピンを外す。
    /// 復元直後は検出前で agent が nil のため、nil から nil ではピンを残す。
    public mutating func setAgent(_ pane: PaneID, _ info: AgentInfo?) {
        updatePane(pane) {
            if $0.agent != nil && info == nil { $0.pinned = false }
            $0.agent = info
        }
    }

    // MARK: - agent 移動

    @discardableResult
    public mutating func nextAgent() -> AgentRef? {
        moveAgent { start, count in
            start.map { ($0 + 1) % count } ?? 0
        } vanished: {
            ($0) % $1
        }
    }

    @discardableResult
    public mutating func previousAgent() -> AgentRef? {
        moveAgent { start, count in
            start.map { ($0 - 1 + count) % count } ?? count - 1
        } vanished: {
            ($0 - 1 + $1) % $1
        }
    }

    /// `fromListed` は一覧内のフォーカス位置(無ければ nil)から行き先を、`vanished` は
    /// 最後に着いた行が消えていたときの、その位置からの行き先を返す
    private mutating func moveAgent(
        fromListed: (Int?, Int) -> Int, vanished: (Int, Int) -> Int
    ) -> AgentRef? {
        let refs = agentOrder
        guard !refs.isEmpty else { return nil }
        let focused = activeTab.focusedPaneID
        let target: Int
        if let i = refs.firstIndex(where: { $0.paneID == focused }) {
            target = fromListed(i, refs.count)
        } else if lastAgentStop.pane == focused {
            target = vanished(lastAgentStop.index, refs.count)
        } else {
            target = fromListed(nil, refs.count)
        }
        let ref = refs[target]
        focusPane(ref.paneID)
        lastAgentStop = LastAgentStop(pane: ref.paneID, index: target)
        return ref
    }

    // MARK: - 内部

    /// activeWorkspaceID を書き換える唯一の入口。active が畳まれたディレクトリの中の space に変わったら開く。
    private mutating func activate(_ id: WorkspaceID) {
        // 利用者が自分で畳んで隠した active を、同じ space への再フォーカスで勝手に開き直さない。
        let changed = activeWorkspaceID != id
        activeWorkspaceID = id
        if changed { tree.reveal(id) }
    }

    private mutating func syncWorkspaceOrder() {
        let byID = Dictionary(uniqueKeysWithValues: workspaces.map { ($0.id, $0) })
        workspaces = tree.leaves.compactMap { byID[$0] }
    }

    /// 見えている space だけを巡る。active が隠れているときは木の並びでその位置から最初に見える space へ移る。
    private mutating func shiftWorkspace(by step: Int) {
        let visible = tree.leaves.filter(isVisible)
        guard !visible.isEmpty else { return }
        if let i = visible.firstIndex(of: activeWorkspaceID) {
            activate(visible[(i + step).wrapped(to: visible.count)])
            return
        }
        let all = tree.leaves
        guard let from = all.firstIndex(of: activeWorkspaceID) else { return }
        for n in 1...all.count {
            let candidate = all[(from + step * n).wrapped(to: all.count)]
            if isVisible(candidate) {
                activate(candidate)
                return
            }
        }
    }

    private var activeWorkspaceIndex: Int {
        workspaces.firstIndex { $0.id == activeWorkspaceID }!
    }

    private var activeIndices: (ws: Int, tab: Int) {
        let wi = activeWorkspaceIndex
        let ti = workspaces[wi].tabs.firstIndex { $0.id == workspaces[wi].activeTabID }!
        return (wi, ti)
    }

    private mutating func updateTab(at loc: (ws: Int, tab: Int), _ body: (inout Tab) -> Void) {
        body(&workspaces[loc.ws].tabs[loc.tab])
    }

    /// workspaces の setter は private(set) なので、別ファイルの拡張から木を差し替えるための入口
    mutating func setTree(_ tree: SplitTree, ofTab id: TabID) {
        guard let loc = location(ofTab: id) else { return }
        updateTab(at: loc) { $0.tree = tree }
    }

    /// pane をタブから外した後の後始末。`panes` は触らない(ペイン自体は別のタブで生き続ける)。
    /// 木が空になるタブは外す。同じワークスペースに他のタブが残ることは呼び出し側が保証する
    mutating func releasePane(_ pane: PaneID, fromTab id: TabID) {
        guard let loc = location(ofTab: id) else { return }
        let tab = workspaces[loc.ws].tabs[loc.tab]
        guard let remaining = tab.tree.removing(pane) else {
            detachTab(at: loc)
            return
        }
        detach(pane, leaving: remaining, at: loc)
    }

    /// pane を木から外し、フォーカスとズームを残ったペインに合わせる。`panes` は触らない
    private mutating func detach(_ pane: PaneID, leaving remaining: SplitTree, at loc: (ws: Int, tab: Int)) {
        updateTab(at: loc) { tab in
            let next = Self.nextFocus(after: pane, in: tab, remaining: remaining)
            let wasFocused = tab.focusedPaneID == pane
            tab.tree = remaining
            tab.forget(pane)
            if wasFocused { tab.focus(next) }
            if tab.zoomedPaneID == pane { tab.zoomedPaneID = nil }
        }
    }

    /// タブを外し、それが active だったら同じ位置に来たタブ(末尾なら 1 つ前)を active にする
    @discardableResult
    private mutating func detachTab(at loc: (ws: Int, tab: Int)) -> Tab {
        let removed = workspaces[loc.ws].tabs.remove(at: loc.tab)
        if workspaces[loc.ws].activeTabID == removed.id {
            let tabs = workspaces[loc.ws].tabs
            workspaces[loc.ws].activeTabID = tabs[min(loc.tab, tabs.count - 1)].id
        }
        return removed
    }

    mutating func appendTab(_ tab: Tab, to wsID: WorkspaceID) {
        guard let wi = workspaces.firstIndex(where: { $0.id == wsID }) else { return }
        workspaces[wi].tabs.append(tab)
        workspaces[wi].activeTabID = tab.id
        activate(wsID)
    }

    mutating func replacePane(_ pane: PaneID, with other: PaneID, inTab id: TabID) {
        guard let loc = location(ofTab: id) else { return }
        updateTab(at: loc) {
            $0.tree = $0.tree.swapping(pane, other)
            if $0.focusedPaneID == pane {
                $0.forget(pane)
                $0.focus(other)
            } else {
                $0.replaceInHistory(pane, with: other)
            }
        }
    }

    /// 掴んだペインが抜けたタブのズームは、別のペインを指していても外す
    mutating func clearZoom(ofTab id: TabID) {
        guard let loc = location(ofTab: id) else { return }
        updateTab(at: loc) { $0.zoomedPaneID = nil }
    }

    /// 履歴の直近のペイン、無ければ左上からの並びで pane の隣
    private static func nextFocus(after pane: PaneID, in tab: Tab, remaining: SplitTree) -> PaneID {
        let before = tab.tree.panes
        let index = before.firstIndex(of: pane)!
        let fallback = index > 0 ? before[index - 1] : before[1]
        return tab.focusHistory.last(where: remaining.contains) ?? fallback
    }

    private func location(ofTab id: TabID) -> (ws: Int, tab: Int)? {
        for (wi, ws) in workspaces.enumerated() {
            if let ti = ws.tabs.firstIndex(where: { $0.id == id }) { return (wi, ti) }
        }
        return nil
    }

    private func location(ofPane id: PaneID) -> (ws: Int, tab: Int)? {
        for (wi, ws) in workspaces.enumerated() {
            if let ti = ws.tabs.firstIndex(where: { $0.tree.contains(id) }) { return (wi, ti) }
        }
        return nil
    }

    private mutating func makePane(cwd: String) -> PaneID {
        let id = PaneID()
        panes[id] = Pane(id: id, cwd: cwd)
        return id
    }

    /// 呼び出し側でワークスペースに他のタブが残ることを保証する。
    private mutating func removeTab(_ id: TabID) -> [PaneID] {
        guard let loc = location(ofTab: id) else { return [] }
        let closed = detachTab(at: loc).tree.panes
        for pane in closed { panes[pane] = nil }
        return closed
    }

    private mutating func shiftTab(by offset: Int) {
        let (wi, ti) = activeIndices
        let count = workspaces[wi].tabs.count
        workspaces[wi].activeTabID = workspaces[wi].tabs[(ti + offset).wrapped(to: count)].id
    }
}

extension Int {
    /// 0..<count を巡る添字にする。負の値は末尾側から数える。count は正であること
    func wrapped(to count: Int) -> Int {
        (self % count + count) % count
    }
}
