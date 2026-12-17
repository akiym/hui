import Foundation
import Testing

@testable import HuiCore

/// 各ワークスペースが「ペイン 1 つのタブ 1 つ」だけの保存形を作る。
private func snapshot(_ cwds: [String], active: Int, names: [String?] = []) -> SessionSnapshot {
    var panes: [String: PaneSnapshot] = [:]
    let workspaces = cwds.enumerated().map { index, cwd -> WorkspaceSnapshot in
        let id = UUID()
        panes[id.uuidString] = PaneSnapshot(cwd: cwd)
        return WorkspaceSnapshot(
            cwd: cwd, customName: index < names.count ? names[index] : nil,
            tabs: [TabSnapshot(name: nil, focused: id, zoomed: nil, tree: .pane(id))])
    }
    return SessionSnapshot(workspaces: workspaces, activeIndex: active, panes: panes)
}

/// 保存時に割り振られる UUID を無視して、構成だけを比べるための形。
private func shape(_ s: SessionSnapshot) -> [String] {
    s.workspaces.map { "\($0.cwd)|\($0.customName ?? "-")|\($0.tabs.count)" }
}

@Test func snapshotUsesIdentityCwd() {
    var s = SessionState(initialCwd: "/home")
    let first = s.focusedPane.id
    s.updatePane(first) { $0.cwd = "/home/src/hui" }
    s.newWorkspace(cwd: "/tmp/p")
    s.renameWorkspace(s.activeWorkspaceID, name: "proj")
    s.updatePane(s.focusedPane.id) { $0.cwd = "" }
    s.newWorkspace(cwd: "/x")
    s.selectWorkspace(s.workspaces[1].id)

    let snapshot = SessionSnapshot(state: s)
    #expect(snapshot.version == 3)
    #expect(snapshot.workspaces.map(\.cwd) == ["/home/src/hui", "/tmp/p", "/x"])
    #expect(snapshot.workspaces.map(\.customName) == [nil, "proj", nil])
    #expect(snapshot.activeIndex == 1)
}

@Test func encodesWithoutNameKeyWhenUnnamed() throws {
    let source = snapshot(["/Users/x", "/Users/x/src/hui"], active: 1, names: [nil, "hui-main"])
    let text = try #require(String(data: try source.encoded(), encoding: .utf8))
    #expect(text.contains("\"version\" : 3"))
    #expect(text.contains("\"active\" : 1"))
    #expect(text.contains("\"active_tab\" : 0"))
    #expect(text.contains("\"cwd\" : \"/Users/x\""))
    #expect(text.contains("\"name\" : \"hui-main\""))
    #expect(text.components(separatedBy: "\"name\"").count == 2)
    #expect(try SessionSnapshot.decode(Data(text.utf8)) == source)
}

@Test func roundTripsWindowFrameAndOmitsItWhenUnset() throws {
    let bare = snapshot(["/a"], active: 0)
    #expect(bare.window == nil)
    #expect(!String(decoding: try bare.encoded(), as: UTF8.self).contains("\"window\""))

    var framed = bare
    framed.window = "1200 800 100 100 0 0 1920 1080 "
    let text = String(decoding: try framed.encoded(), as: UTF8.self)
    #expect(text.contains("\"window\" : \"1200 800 100 100 0 0 1920 1080 \""))
    #expect(try SessionSnapshot.decode(Data(text.utf8)) == framed)
    #expect(try SessionSnapshot.decode(Data(text.utf8)) != bare)
    // 保存形に window が無い古いファイルも読める
    #expect(try SessionSnapshot.decode(try bare.encoded()).window == nil)
}

@Test func keepingPreservesWindowFrame() {
    var source = snapshot(["/gone", "/a"], active: 1)
    source.window = "1200 800 100 100 0 0 1920 1080 "
    #expect(source.keeping { $0 != "/gone" }.window == source.window)
}

@Test func decodesSpecExampleV2() throws {
    let a = "11111111-1111-1111-1111-111111111111"
    let b = "22222222-2222-2222-2222-222222222222"
    let json = """
        {"version": 2, "active": 1, "workspaces": [
          {"cwd": "/Users/x", "active_tab": 0, "tabs": [
            {"name": null, "focused": "\(a)", "zoomed": null, "tree": {"pane": "\(a)"}}
          ]},
          {"cwd": "/tmp", "name": "tmp", "active_tab": 1, "tabs": [
            {"name": "edit", "focused": "\(b)", "zoomed": "\(b)",
             "tree": {"split": "horizontal", "ratio": 0.5, "first": {"pane": "\(a)"}, "second": {"pane": "\(b)"}}}
          ]}
        ], "panes": {"\(a)": {"cwd": "/Users/x"}, "\(b)": {"cwd": "/tmp/sub"}}}
        """
    let snap = try SessionSnapshot.decode(Data(json.utf8))
    #expect(snap.version == 3)
    #expect(snap.activeIndex == 1)
    #expect(snap.workspaces[0].tabs[0].name == nil)
    #expect(snap.workspaces[1].customName == "tmp")
    #expect(snap.workspaces[1].activeTab == 1)
    let ua = try #require(UUID(uuidString: a))
    let ub = try #require(UUID(uuidString: b))
    #expect(
        snap.workspaces[1].tabs[0].tree
            == .split(axis: .horizontal, ratio: 0.5, first: .pane(ua), second: .pane(ub)))
    #expect(snap.workspaces[1].tabs[0].zoomed == ub)
    #expect(snap.panes.count == 2)
    #expect(snap.panes[b] == PaneSnapshot(cwd: "/tmp/sub"))
}

@Test func decodesTabWithoutNameAndZoomedKeys() throws {
    let a = UUID().uuidString
    let json = """
        {"version": 2, "active": 0, "workspaces": [{"cwd": "/w", "active_tab": 0, "tabs": [
          {"focused": "\(a)", "tree": {"pane": "\(a)"}}]}], "panes": {"\(a)": {"cwd": "/w"}}}
        """
    let snap = try SessionSnapshot.decode(Data(json.utf8))
    #expect(snap.workspaces[0].tabs[0].name == nil)
    #expect(snap.workspaces[0].tabs[0].zoomed == nil)
}

@Test func rejectsOtherVersions() {
    #expect(throws: SessionSnapshotError.unsupportedVersion(9)) {
        try SessionSnapshot.decode(Data(#"{"version": 9}"#.utf8))
    }
    #expect(throws: SessionSnapshotError.unsupportedVersion(1)) {
        try SessionSnapshot.decode(Data(#"{"version": 1, "active": 0, "workspaces": [{"cwd": "/a"}]}"#.utf8))
    }
    #expect(throws: SessionSnapshotError.unsupportedVersion(0)) {
        try SessionSnapshot.decode(Data(#"{"version": 0, "active": 0, "workspaces": []}"#.utf8))
    }
    #expect(throws: (any Error).self) {
        try SessionSnapshot.decode(Data("{".utf8))
    }
}

@Test func snapshotCapturesTabsTreeAndPanes() throws {
    var s = SessionState(initialCwd: "/w")
    let a = s.focusedPane.id
    let split = s.splitPane(a, axis: .horizontal, cwd: "/w/sub")
    let b = try #require(split)
    s.setRatio(0.3, at: [])
    s.renameTab(s.activeTab.id, name: "edit")
    s.toggleZoom()
    let t2 = s.newTab(in: s.activeWorkspaceID, cwd: "/w")
    s.selectTab(position: 1)
    let snap = SessionSnapshot(state: s)
    #expect(snap.version == 3)
    #expect(snap.workspaces[0].activeTab == 0)
    #expect(snap.workspaces[0].tabs.count == 2)
    #expect(
        snap.workspaces[0].tabs[0]
            == TabSnapshot(
                name: "edit", focused: b.uuid, zoomed: b.uuid,
                tree: .split(axis: .horizontal, ratio: 0.3, first: .pane(a.uuid), second: .pane(b.uuid))))
    #expect(snap.workspaces[0].tabs[1].tree == .pane(t2.uuid))
    #expect(snap.panes[b.uuid.uuidString] == PaneSnapshot(cwd: "/w/sub"))
    #expect(snap.panes.count == 3)
    let restored = try #require(SessionState(restoring: snap))
    #expect(SessionSnapshot(state: restored) == snap)
    #expect(restored.panes[b] != nil)
}

@Test func keepingDropsUnusableAndRemapsActive() {
    let usable: (String) -> Bool = { !$0.hasPrefix("/gone") }
    func kept(_ cwds: [String], active: Int) -> SessionSnapshot {
        snapshot(cwds, active: active).keeping(usable)
    }
    // アクティブが残る
    #expect(kept(["/a", "/gone1", "/b"], active: 2).activeIndex == 1)
    #expect(shape(kept(["/a", "/gone1", "/b"], active: 2)) == ["/a|-|1", "/b|-|1"])
    // アクティブが捨てられたら、残った中で最も近い前のもの
    #expect(kept(["/a", "/gone1", "/gone2", "/b"], active: 2).activeIndex == 0)
    // 前に残るものが無ければ先頭
    #expect(kept(["/gone1", "/a", "/b"], active: 0).activeIndex == 0)
    // 全部捨てられる
    #expect(kept(["/gone1", "/gone2"], active: 1).workspaces.isEmpty)
    // 名前は保たれる
    let named = snapshot(["/gone", "/a"], active: 1, names: ["x", "y"]).keeping(usable)
    #expect(shape(named) == ["/a|y|1"])
}

@Test func keepingClampsOutOfRangeActive() {
    #expect(snapshot(["/a", "/b"], active: 5).keeping { _ in true }.activeIndex == 0)
    #expect(snapshot(["/a", "/b"], active: -1).keeping { _ in true }.activeIndex == 0)
}

@Test func keepingDropsPanesOfDroppedWorkspaces() {
    let source = snapshot(["/gone", "/a"], active: 1)
    let goneID = source.workspaces[0].tabs[0].focused
    let aID = source.workspaces[1].tabs[0].focused
    let result = source.keeping { $0 != "/gone" }
    #expect(result.panes.count == 1)
    #expect(result.panes[goneID.uuidString] == nil)
    #expect(result.panes[aID.uuidString] == PaneSnapshot(cwd: "/a"))
    #expect(source.keeping { _ in true } == source)
}

@Test func restoringRebuildsLayoutWithSamePaneIDs() throws {
    let source = snapshot(["/a", "/b"], active: 1, names: [nil, "bee"])
    let s = try #require(SessionState(restoring: source))
    #expect(s.workspaces.count == 2)
    #expect(s.panes.count == 2)
    #expect(s.workspaces.map(\.cwd) == ["/a", "/b"])
    #expect(s.workspaces.map(\.customName) == [nil, "bee"])
    #expect(s.activeWorkspaceID == s.workspaces[1].id)
    for ws in s.workspaces {
        #expect(ws.tabs.count == 1)
        #expect(s.panes[ws.tabs[0].tree.panes[0]]?.cwd == ws.cwd)
        #expect(s.identityCwd(of: ws) == ws.cwd)
    }
    #expect(s.focusedPane.cwd == "/b")
    #expect(SessionSnapshot(state: s) == source)
}

@Test func restoringRepairsInconsistentTabs() throws {
    let p = UUID()
    let q = UUID()
    let ghost = UUID()
    let snap = SessionSnapshot(
        workspaces: [
            WorkspaceSnapshot(
                cwd: "/w", customName: nil, activeTab: 9,
                tabs: [
                    TabSnapshot(name: nil, focused: p, zoomed: nil, tree: .pane(p)),
                    TabSnapshot(name: "x", focused: ghost, zoomed: nil, tree: .pane(ghost)),
                    TabSnapshot(
                        name: nil, focused: q, zoomed: nil,
                        tree: .split(axis: .vertical, ratio: 0.5, first: .pane(p), second: .pane(q))),
                ])
        ],
        activeIndex: 0,
        panes: [p.uuidString: PaneSnapshot(cwd: "/w"), q.uuidString: PaneSnapshot(cwd: "/w/q")])
    let s = try #require(SessionState(restoring: snap))
    let ws = s.workspaces[0]
    #expect(ws.tabs.count == 3)
    #expect(ws.activeTabID == ws.tabs[0].id)
    #expect(ws.tabs[0].tree == .leaf(PaneID(uuid: p)))
    #expect(ws.tabs[1].name == "x")
    #expect(ws.tabs[1].tree.panes.count == 1 && ws.tabs[1].tree.panes[0] != PaneID(uuid: ghost))
    #expect(ws.tabs[2].tree.panes.count == 1)
    #expect(s.panes.count == 3)
    for tab in ws.tabs { #expect(tab.tree.contains(tab.focusedPaneID)) }
}

@Test func restoringRepairsBadFocusAndZoom() throws {
    let p = UUID()
    let q = UUID()
    let panes = [p.uuidString: PaneSnapshot(cwd: "/w"), q.uuidString: PaneSnapshot(cwd: "/w")]
    let snap = SessionSnapshot(
        workspaces: [
            WorkspaceSnapshot(
                cwd: "/w",
                tabs: [
                    TabSnapshot(name: "f", focused: q, zoomed: nil, tree: .pane(p)),
                    TabSnapshot(name: "z", focused: p, zoomed: q, tree: .pane(p)),
                ])
        ],
        activeIndex: 0, panes: panes)
    let s = try #require(SessionState(restoring: snap))
    let tabs = s.workspaces[0].tabs
    #expect(tabs.map(\.name) == ["f", "z"])
    // 先頭のタブが p を使い切るので、不正な 2 つ目のタブは新しいペインになる
    #expect(tabs[0].tree.panes.count == 1 && tabs[0].tree.panes[0] != PaneID(uuid: p))
    #expect(tabs[1].tree.panes.count == 1 && tabs[1].zoomedPaneID == nil)
    #expect(s.panes.count == 2)
}

@Test func restoringEmptyTabsGetsFreshTab() throws {
    let snap = SessionSnapshot(workspaces: [WorkspaceSnapshot(cwd: "/w", tabs: [])], activeIndex: 0, panes: [:])
    let s = try #require(SessionState(restoring: snap))
    #expect(s.workspaces[0].tabs.count == 1)
    #expect(s.focusedPane.cwd == "/w")
}

@Test func restoringEmptySnapshotIsNil() {
    #expect(SessionState(restoring: snapshot([], active: 0)) == nil)
}

@Test func restoringClampsOutOfRangeActive() throws {
    let s = try #require(SessionState(restoring: snapshot(["/a", "/b"], active: 7)))
    #expect(s.activeWorkspaceID == s.workspaces[0].id)
}

@Test func pinnedIsOptionalOnDiskAndAgentListIsNotWritten() throws {
    var s = SessionState(initialCwd: "/a")
    let a = s.focusedPane.id
    let b = s.splitPane(a, axis: .horizontal, cwd: "/a")!
    s.setPinned(a, true)
    let json = String(decoding: try SessionSnapshot(state: s).encoded(), as: UTF8.self)
    #expect(json.contains(#""pinned" : true"#))
    #expect(!json.contains("agent_list"))
    let snapshot = try SessionSnapshot.decode(Data(json.utf8))
    #expect(snapshot.panes[a.uuid.uuidString]?.pinned == true)
    #expect(snapshot.panes[b.uuid.uuidString]?.pinned == nil)
}

@Test func oldSnapshotUsesDefaults() throws {
    let a = UUID()
    let json = """
        {"version":2,"active":0,"agent_list":"workspace","panes":{"\(a.uuidString)":{"cwd":"/a"}},
         "workspaces":[{"cwd":"/a","active_tab":0,"tabs":[{"focused":"\(a.uuidString)","tree":{"pane":"\(a.uuidString)"}}]}]}
        """
    let s = try #require(SessionState(restoring: try SessionSnapshot.decode(Data(json.utf8))))
    #expect(s.panes[PaneID(uuid: a)]?.pinned == false)
}

private func space(_ cwd: String) -> (WorkspaceSnapshot, String, PaneSnapshot) {
    let id = UUID()
    return (
        WorkspaceSnapshot(cwd: cwd, tabs: [TabSnapshot(name: nil, focused: id, zoomed: nil, tree: .pane(id))]),
        id.uuidString, PaneSnapshot(cwd: cwd)
    )
}

private func nested(_ build: (inout [String: PaneSnapshot]) -> [SidebarItemSnapshot], active: Int) -> SessionSnapshot {
    var panes: [String: PaneSnapshot] = [:]
    let items = build(&panes)
    return SessionSnapshot(items: items, activeIndex: active, panes: panes)
}

private func leaf(_ cwd: String, _ panes: inout [String: PaneSnapshot]) -> SidebarItemSnapshot {
    let (ws, key, pane) = space(cwd)
    panes[key] = pane
    return .space(ws)
}

private let v3Json: String = {
    let a = "11111111-1111-1111-1111-111111111111"
    let b = "22222222-2222-2222-2222-222222222222"
    let c = "33333333-3333-3333-3333-333333333333"
    func ws(_ cwd: String, _ id: String) -> String {
        #"{"cwd": "\#(cwd)", "active_tab": 0, "tabs": [{"focused": "\#(id)", "tree": {"pane": "\#(id)"}}]}"#
    }
    return """
        {"version": 3, "active": 2, "items": [
          \(ws("/a", a)),
          {"name": "hui", "collapsed": false, "items": [
            \(ws("/b", b)),
            {"name": "server", "collapsed": true, "items": [\(ws("/c", c))]}
          ]}
        ], "panes": {"\(a)": {"cwd": "/a"}, "\(b)": {"cwd": "/b"}, "\(c)": {"cwd": "/c"}}}
        """
}()

@Test func snapshotCapturesDirectories() throws {
    var s = SessionState(initialCwd: "/a")
    s.newWorkspace(cwd: "/b")
    let b = s.activeWorkspaceID
    s.newWorkspace(cwd: "/c")
    let c = s.activeWorkspaceID
    let huiOpt = s.wrapInDirectory(b, name: "hui")
    let hui = try #require(huiOpt)
    let serverOpt = s.createDirectory(in: hui, name: "server")
    let server = try #require(serverOpt)
    s.moveNode(.space(c), to: server, at: 0)
    s.selectWorkspace(c)
    s.toggleDirectory(server)

    let snap = SessionSnapshot(state: s)
    #expect(snap.items.count == 2)
    guard case .space(let first) = snap.items[0] else {
        Issue.record("not a space")
        return
    }
    #expect(first.cwd == "/a")
    guard case .directory(let name, let collapsed, let children) = snap.items[1] else {
        Issue.record("not a directory")
        return
    }
    #expect(name == "hui" && !collapsed && children.count == 2)
    guard case .directory(let inner, let innerCollapsed, let innerItems) = children[1] else {
        Issue.record("not a directory")
        return
    }
    #expect(inner == "server" && innerCollapsed && innerItems.count == 1)
    #expect(snap.activeIndex == 2)
    #expect(snap.workspaces.map(\.cwd) == ["/a", "/b", "/c"])
}

@Test func encodesDirectoryItemsAndRoundTrips() throws {
    let source = nested(
        { panes in
            let a = leaf("/a", &panes)
            let b = leaf("/b", &panes)
            return [a, .directory(name: "server", collapsed: true, items: [b])]
        }, active: 1)
    let text = String(decoding: try source.encoded(), as: UTF8.self)
    #expect(text.contains("\"items\" :"))
    #expect(text.contains("\"collapsed\" : true"))
    #expect(text.contains("\"name\" : \"server\""))
    #expect(text.contains("\"active_tab\" : 0"))
    #expect(text.contains("\"cwd\" : \"/a\""))
    #expect(try SessionSnapshot.decode(Data(text.utf8)) == source)
}

@Test func decodesSpecExampleV3() throws {
    let snap = try SessionSnapshot.decode(Data(v3Json.utf8))
    #expect(snap.version == 3)
    #expect(snap.activeIndex == 2)
    #expect(snap.items.count == 2)
    guard case .directory(let name, let collapsed, let children) = snap.items[1] else {
        Issue.record("not a directory")
        return
    }
    #expect(name == "hui" && !collapsed && children.count == 2)
    guard case .directory(let inner, let innerCollapsed, let innerItems) = children[1] else {
        Issue.record("not a directory")
        return
    }
    #expect(inner == "server" && innerCollapsed && innerItems.count == 1)
    #expect(snap.workspaces.map(\.cwd) == ["/a", "/b", "/c"])
}

@Test func decodesVersion2AsFlatItems() throws {
    let a = UUID().uuidString
    let b = UUID().uuidString
    let json = """
        {"version": 2, "active": 1, "workspaces": [
          {"cwd": "/x", "active_tab": 0, "tabs": [{"focused": "\(a)", "tree": {"pane": "\(a)"}}]},
          {"cwd": "/y", "name": "why", "active_tab": 0, "tabs": [{"focused": "\(b)", "tree": {"pane": "\(b)"}}]}
        ], "panes": {"\(a)": {"cwd": "/x"}, "\(b)": {"cwd": "/y"}}, "agent_list": "priority"}
        """
    let snap = try SessionSnapshot.decode(Data(json.utf8))
    #expect(snap.version == 3)
    #expect(snap.items.count == 2)
    #expect(snap.items.allSatisfy { if case .space = $0 { true } else { false } })
    #expect(snap.workspaces.map(\.cwd) == ["/x", "/y"])
    #expect(snap.workspaces[1].customName == "why")
    #expect(snap.activeIndex == 1)
    #expect(snap.panes.count == 2)
}

@Test func keepingLeavesEmptyDirectory() {
    let source = nested(
        { panes in
            let a = leaf("/a", &panes)
            let gone = leaf("/gone", &panes)
            return [a, .directory(name: "d", collapsed: false, items: [gone])]
        }, active: 1)
    let goneKey = source.workspaces[1].tabs[0].focused.uuidString
    let result = source.keeping { $0 != "/gone" }
    #expect(result.items.count == 2)
    #expect(result.items[1] == .directory(name: "d", collapsed: false, items: []))
    #expect(result.activeIndex == 0)
    #expect(result.panes[goneKey] == nil)
    #expect(result.panes.count == 1)
}

@Test func keepingRemapsActiveAcrossDirectories() {
    let source = nested(
        { panes in
            let gone = leaf("/gone", &panes)
            let b = leaf("/b", &panes)
            let c = leaf("/c", &panes)
            return [.directory(name: "d", collapsed: false, items: [gone, b]), c]
        }, active: 2)
    #expect(source.keeping { $0 != "/gone" }.activeIndex == 1)
}

@Test func restoringRebuildsTreeAndCollapsed() throws {
    let snap = try SessionSnapshot.decode(Data(v3Json.utf8))
    let s = try #require(SessionState(restoring: snap))
    #expect(s.tree.leaves == s.workspaces.map(\.id))
    let a = s.workspaces[0].id
    let b = s.workspaces[1].id
    let c = s.workspaces[2].id
    guard case .directory(let hui, let children) = s.tree.nodes[1],
        case .directory(let server, _) = children[1]
    else {
        Issue.record("tree shape")
        return
    }
    #expect(
        s.tree.rows == [
            SidebarRow(node: .space(a), depth: 0),
            SidebarRow(node: .directory(hui.id), depth: 0),
            SidebarRow(node: .space(b), depth: 1),
            SidebarRow(node: .directory(server.id), depth: 1),
        ])
    #expect(hui.name == "hui" && !hui.collapsed)
    #expect(server.name == "server" && server.collapsed)
    #expect(s.activeWorkspaceID == c)
    #expect(!s.isVisible(c))
}

@Test func restoringGivesEmptyDirectoryNameAPlaceholder() throws {
    let source = nested(
        { panes in
            [leaf("/a", &panes), .directory(name: "", collapsed: false, items: [])]
        }, active: 0)
    let s = try #require(SessionState(restoring: source))
    guard case .directory(let dir, _) = s.tree.nodes[1] else {
        Issue.record("tree shape")
        return
    }
    #expect(dir.name == "Untitled")
}

@Test func version3IgnoresAgentList() throws {
    let a = UUID().uuidString
    let json = """
        {"version": 3, "active": 0, "items": [
          {"cwd": "/x", "active_tab": 0, "tabs": [{"focused": "\(a)", "tree": {"pane": "\(a)"}}]}
        ], "panes": {"\(a)": {"cwd": "/x"}}, "agent_list": "workspace"}
        """
    let snap = try SessionSnapshot.decode(Data(json.utf8))
    #expect(snap.workspaces.map(\.cwd) == ["/x"])
}
