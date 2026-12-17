import Foundation
import Testing

@testable import HuiCore

@Suite struct CommandPaletteTests {
    private func items(_ s: SessionState) -> [PaletteItem] {
        CommandPalette.items(state: s, home: "/home/u") { ws in s.identityCwd(of: ws) }
    }

    @Test func spacesComeFirstInTreeOrderThenAgentsInPriorityOrder() {
        var s = SessionState(initialCwd: "/home/u/a")
        let a = s.focusedPane.id
        let b = s.newWorkspace(cwd: "/home/u/b")
        let c = s.newWorkspace(cwd: "/home/u/c")
        s.setAgent(a, AgentInfo(kind: .claude, state: .idle))
        s.setAgent(c, AgentInfo(kind: .codex, state: .blocked))
        _ = b
        let targets = items(s).map(\.target)
        let ws = s.workspaces.map(\.id)
        #expect(Array(targets.prefix(3)) == ws.map { PaletteTarget.space($0) })
        #expect(
            targets.dropFirst(3).compactMap { t -> PaneID? in if case .agent(let r) = t { r.paneID } else { nil } } == [
                c, a,
            ])  // blocked が先
    }

    @Test func spaceItemCarriesNameAndTildeCwd() {
        var s = SessionState(initialCwd: "/home/u/proj")
        s.renameWorkspace(s.activeWorkspaceID, name: "Work")
        let item = items(s)[0]
        #expect(item.title == "/home/u/proj")  // spaceName の戻りがそのまま title
        #expect(item.keywords == ["/home/u/proj", "~/proj"])
    }

    @Test func agentItemUsesSessionNameAndIsEmptyWithoutOne() {
        var s = SessionState(initialCwd: "/home/u/proj")
        let p = s.focusedPane.id
        s.setAgent(p, AgentInfo(kind: .claude, state: .working))
        s.updatePane(p) { $0.title = "✳ Fix palette" }
        let named = items(s).last!
        #expect(named.title == "Fix palette")
        #expect(named.keywords == ["Fix palette", "/home/u/proj", "1", "claude", "working"])
        s.updatePane(p) { $0.title = "Claude Code" }
        s.renameTab(s.activeTab.id, name: "main")
        s.setPinned(p, true)
        let fallback = items(s).last!
        #expect(fallback.title == "")
        #expect(fallback.keywords == ["/home/u/proj", "main", "claude", "working", "pinned"])
    }

    @Test func summaryReplacesSessionNameInTitleAndKeywords() {
        var s = SessionState(initialCwd: "/home/u/proj")
        let p = s.focusedPane.id
        s.setAgent(p, AgentInfo(kind: .other, state: .done, app: "make", summary: "make finished"))
        s.updatePane(p) { $0.title = "~/proj" }
        let item = items(s).last!
        #expect(item.title == "make finished")
        #expect(item.keywords.first == "make finished")
    }

    @Test func otherKindItemCarriesAppInKeywords() {
        var s = SessionState(initialCwd: "/home/u/proj")
        let p = s.focusedPane.id
        s.setAgent(p, AgentInfo(kind: .other, state: .working, app: "make"))
        s.renameTab(s.activeTab.id, name: "main")
        let item = items(s).last!
        #expect(item.keywords == ["/home/u/proj", "main", "other", "make", "working"])
    }

    @Test func agentScopeLeavesOutSpaces() {
        var s = SessionState(initialCwd: "/home/u/a")
        let a = s.focusedPane.id
        _ = s.newWorkspace(cwd: "/home/u/b")
        let c = s.newWorkspace(cwd: "/home/u/c")
        s.setAgent(a, AgentInfo(kind: .claude, state: .idle))
        s.setAgent(c, AgentInfo(kind: .codex, state: .blocked))
        let agents = CommandPalette.items(state: s, home: "/home/u", scope: .agents) { ws in s.identityCwd(of: ws) }
        #expect(agents == items(s).filter { if case .agent = $0.target { true } else { false } })
        #expect(agents.count == 2)
    }

    @Test func stateWords() {
        #expect(CommandPalette.stateWord(.blocked) == "needs you")
        #expect(CommandPalette.stateWord(.done) == "done")
        #expect(CommandPalette.stateWord(.working) == "working")
        #expect(CommandPalette.stateWord(.idle) == "idle")
        #expect(CommandPalette.stateWord(.unknown) == "idle")
        #expect(CommandPalette.stateWord(nil) == "idle")
    }

    @Test func filterIsCaseInsensitiveAndOfWords() {
        let a = PaletteItem(target: .space(WorkspaceID()), title: "hui", keywords: ["hui", "~/src/hui"])
        let b = PaletteItem(target: .space(WorkspaceID()), title: "Herdr", keywords: ["Herdr", "~/src/herdr"])
        let all = [a, b]
        #expect(CommandPalette.filter(all, query: "") == all)
        #expect(CommandPalette.filter(all, query: "   ") == all)
        #expect(CommandPalette.filter(all, query: "HU") == [a])
        #expect(CommandPalette.filter(all, query: "src h") == all)
        #expect(CommandPalette.filter(all, query: "src herdr") == [b])
        #expect(CommandPalette.filter(all, query: "nope") == [])
    }

    @Test func duplicateTitlesBothSurvive() {
        var s = SessionState(initialCwd: "/a")
        let p1 = s.focusedPane.id
        let p2 = s.newWorkspace(cwd: "/b")
        for p in [p1, p2] {
            s.setAgent(p, AgentInfo(kind: .claude, state: .idle))
            s.updatePane(p) { $0.title = "same" }
        }
        let hits = CommandPalette.filter(items(s), query: "same")
        #expect(hits.count == 2)
        #expect(hits.map(\.title) == ["same", "same"])
    }

    @Test func stepWraps() {
        #expect(CommandPalette.step(0, by: -1, count: 3) == 2)
        #expect(CommandPalette.step(2, by: 1, count: 3) == 0)
        #expect(CommandPalette.step(1, by: 1, count: 3) == 2)
        #expect(CommandPalette.step(0, by: 1, count: 0) == 0)
    }
}

@Suite struct RecentTargetsTests {
    private func items(_ s: SessionState) -> [PaletteItem] {
        CommandPalette.items(state: s, home: "/home/u") { ws in s.identityCwd(of: ws) }
    }

    @Test func noteMovesToFrontAndDedups() {
        var recent = RecentTargets()
        let a = PaletteTarget.space(WorkspaceID())
        let b = PaletteTarget.space(WorkspaceID())
        recent.note(a)
        recent.note(b)
        recent.note(a)
        #expect(recent.targets == [a, b])
    }

    @Test func noteKeepsAtMostTheLimit() {
        var recent = RecentTargets()
        for _ in 0..<(RecentTargets.limit + 5) { recent.note(.space(WorkspaceID())) }
        #expect(recent.targets.count == RecentTargets.limit)
    }

    @Test func currentIsAgentWhenFocusedPaneHasOneOtherwiseSpace() {
        var s = SessionState(initialCwd: "/a")
        let p = s.focusedPane.id
        #expect(RecentTargets.current(of: s) == .space(s.activeWorkspaceID))
        s.setAgent(p, AgentInfo(kind: .claude, state: .idle))
        #expect(
            RecentTargets.current(of: s)
                == .agent(AgentRef(workspaceID: s.activeWorkspaceID, tabID: s.activeTab.id, paneID: p)))
    }

    @Test func emptyQueryPutsRecentFirstThenTheRest() {
        var s = SessionState(initialCwd: "/a")
        let a = s.activeWorkspaceID
        let bPane = s.newWorkspace(cwd: "/b")
        let b = s.activeWorkspaceID
        _ = s.newWorkspace(cwd: "/c")
        let c = s.activeWorkspaceID
        s.setAgent(bPane, AgentInfo(kind: .claude, state: .working))
        let agent = PaletteTarget.agent(AgentRef(workspaceID: b, tabID: s.workspaces[1].activeTabID, paneID: bPane))
        let gone = PaletteTarget.space(WorkspaceID())
        let sections = CommandPalette.sections(items(s), query: "", recent: [agent, .space(a), gone])
        #expect(sections.map(\.title) == ["Recent", "Spaces"])
        #expect(sections[0].items.map(\.target) == [agent, .space(a)])
        #expect(sections[1].items.map(\.target) == [.space(b), .space(c)])
    }

    @Test func emptyQueryPutsNeedsYouAndDoneAboveRecent() {
        var s = SessionState(initialCwd: "/a")
        let a = s.activeWorkspaceID
        let aPane = s.focusedPane.id
        let bPane = s.newWorkspace(cwd: "/b")
        let b = s.activeWorkspaceID
        let cPane = s.newWorkspace(cwd: "/c")
        let c = s.activeWorkspaceID
        let dPane = s.newWorkspace(cwd: "/d")
        let d = s.activeWorkspaceID
        s.setAgent(aPane, AgentInfo(kind: .claude, state: .working))
        s.setAgent(bPane, AgentInfo(kind: .claude, state: .done, since: Date(timeIntervalSince1970: 1)))
        s.setAgent(cPane, AgentInfo(kind: .codex, state: .blocked))
        s.setAgent(dPane, AgentInfo(kind: .claude, state: .done, since: Date(timeIntervalSince1970: 2)))
        let agent = { (ws: WorkspaceID, pane: PaneID) in
            PaletteTarget.agent(
                AgentRef(workspaceID: ws, tabID: s.workspaces.first { $0.id == ws }!.activeTabID, paneID: pane))
        }
        let sections = CommandPalette.sections(
            items(s), query: "", recent: [agent(d, dPane), agent(b, bPane), .space(a)])
        #expect(sections.map(\.title) == ["Needs you", "Done", "Recent", "Spaces", "Agents"])
        #expect(sections[0].items.map(\.target) == [agent(c, cPane)])
        // Done は新しい順。Recent にあっても上の節に出したものは Recent から外す
        #expect(sections[1].items.map(\.target) == [agent(d, dPane), agent(b, bPane)])
        #expect(sections[2].items.map(\.target) == [.space(a)])
        #expect(sections[3].items.map(\.target) == [.space(b), .space(c), .space(d)])
        #expect(sections[4].items.map(\.target) == [agent(a, aPane)])
    }

    @Test func nonEmptyQueryKeepsAgentsInPlace() {
        var s = SessionState(initialCwd: "/a")
        let bPane = s.newWorkspace(cwd: "/b")
        s.setAgent(bPane, AgentInfo(kind: .claude, state: .done))
        let sections = CommandPalette.sections(items(s), query: "b", recent: [])
        #expect(sections.map(\.title) == ["Spaces", "Agents"])
    }

    @Test func itemsCarryTheAgentState() {
        var s = SessionState(initialCwd: "/a")
        let bPane = s.newWorkspace(cwd: "/b")
        s.setAgent(bPane, AgentInfo(kind: .claude, state: .blocked))
        let states = items(s).map(\.agentState)
        #expect(states == [nil, nil, .blocked])
    }

    @Test func nonEmptyQueryIgnoresRecent() {
        var s = SessionState(initialCwd: "/a")
        let a = s.activeWorkspaceID
        _ = s.newWorkspace(cwd: "/b")
        let sections = CommandPalette.sections(items(s), query: "b", recent: [.space(a)])
        #expect(sections.map(\.title) == ["Spaces"])
        #expect(sections[0].items.map(\.title) == ["/b"])
    }

    @Test func emptySectionsAreOmitted() {
        let s = SessionState(initialCwd: "/a")
        #expect(CommandPalette.sections(items(s), query: "zzz", recent: []).isEmpty)
        #expect(CommandPalette.sections(items(s), query: "", recent: []).map(\.title) == ["Spaces"])
    }

    @Test func agentScopeDropsSpacesFromRecentAndGoesBackToTheLastAgent() {
        var s = SessionState(initialCwd: "/a")
        let a = s.activeWorkspaceID
        let bPane = s.newWorkspace(cwd: "/b")
        let b = s.activeWorkspaceID
        let cPane = s.newWorkspace(cwd: "/c")
        let c = s.activeWorkspaceID
        s.setAgent(bPane, AgentInfo(kind: .claude, state: .working))
        s.setAgent(cPane, AgentInfo(kind: .claude, state: .idle))
        let agent = { (ws: WorkspaceID, pane: PaneID) in
            PaletteTarget.agent(
                AgentRef(workspaceID: ws, tabID: s.workspaces.first { $0.id == ws }!.activeTabID, paneID: pane))
        }
        let agents = CommandPalette.items(state: s, home: "/home/u", scope: .agents) { ws in s.identityCwd(of: ws) }
        let sections = CommandPalette.sections(agents, query: "", recent: [.space(a), agent(c, cPane)])
        #expect(sections.map(\.title) == ["Recent", "Agents"])
        #expect(sections[0].items.map(\.target) == [agent(c, cPane)])
        #expect(sections[1].items.map(\.target) == [agent(b, bPane)])
        // agent のいないペインから開くと、最後にいた agent が選ばれる
        #expect(CommandPalette.defaultIndex(sections, current: .space(a)) == 0)
    }

    @Test func defaultIndexIsThePlaceBeforeTheCurrentOne() {
        let a = PaletteTarget.space(WorkspaceID())
        let b = PaletteTarget.space(WorkspaceID())
        let item = { (t: PaletteTarget) in PaletteItem(target: t, title: "", keywords: []) }
        let recent = PaletteSection(kind: .recent, items: [item(a), item(b)])
        #expect(CommandPalette.defaultIndex([recent], current: a) == 1)
        #expect(CommandPalette.defaultIndex([recent], current: b) == 0)
        #expect(CommandPalette.defaultIndex([PaletteSection(kind: .recent, items: [item(a)])], current: a) == 0)
        #expect(
            CommandPalette.defaultIndex([PaletteSection(kind: .spaces, items: [item(a), item(b)])], current: a) == 0)
        #expect(CommandPalette.defaultIndex([], current: a) == 0)
    }

    @Test func defaultIndexPrefersAgentsThatChangedState() {
        let a = PaletteTarget.space(WorkspaceID())
        let b = PaletteTarget.space(WorkspaceID())
        let blocked = PaletteTarget.agent(AgentRef(workspaceID: WorkspaceID(), tabID: TabID(), paneID: PaneID()))
        let done = PaletteTarget.agent(AgentRef(workspaceID: WorkspaceID(), tabID: TabID(), paneID: PaneID()))
        let item = { (t: PaletteTarget) in PaletteItem(target: t, title: "", keywords: []) }
        let recent = PaletteSection(kind: .recent, items: [item(a), item(b)])
        // 状態が変わった agent があればそれが先頭。Recent の先頭が今いる場所でも動かさない
        #expect(
            CommandPalette.defaultIndex([PaletteSection(kind: .done, items: [item(done)]), recent], current: a) == 0)
        // 今見ている blocked のペインが先頭なら、その次
        #expect(
            CommandPalette.defaultIndex(
                [
                    PaletteSection(kind: .needsYou, items: [item(blocked)]),
                    PaletteSection(kind: .done, items: [item(done)]), recent,
                ],
                current: blocked) == 1)
        #expect(
            CommandPalette.defaultIndex(
                [PaletteSection(kind: .needsYou, items: [item(blocked)]), recent], current: blocked) == 1)
        #expect(
            CommandPalette.defaultIndex([PaletteSection(kind: .needsYou, items: [item(blocked)])], current: blocked)
                == 0)
    }
}
