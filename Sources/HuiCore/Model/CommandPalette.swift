import Foundation

public enum PaletteTarget: Hashable, Sendable {
    case space(WorkspaceID)
    case agent(AgentRef)
}

public struct PaletteItem: Equatable, Sendable {
    public let target: PaletteTarget
    public let title: String
    public let keywords: [String]
    /// agent の行だけ持つ。空 query のときに blocked / done を Recent の上に出すため
    public let agentState: AgentState?

    public init(target: PaletteTarget, title: String, keywords: [String], agentState: AgentState? = nil) {
        self.target = target
        self.title = title
        self.keywords = keywords
        self.agentState = agentState
    }
}

public enum PaletteScope: Equatable, Sendable { case all, agents }

public enum CommandPalette {
    /// space を木の順に、続いて agent を agentOrder の順に並べる
    public static func items(
        state: SessionState, home: String, scope: PaletteScope = .all, spaceName: (Workspace) -> String
    ) -> [PaletteItem] {
        var result: [PaletteItem] =
            scope == .agents
            ? []
            : state.workspaces.map { ws in
                let title = spaceName(ws)
                return PaletteItem(
                    target: .space(ws.id), title: title,
                    keywords: [title, tilde(state.identityCwd(of: ws), home: home)])
            }
        for ref in state.agentOrder {
            guard let ws = state.workspace(ref.workspaceID), let tab = state.tab(ref.tabID),
                let pane = state.panes[ref.paneID], let agent = pane.agent
            else { continue }
            let tabName = state.displayName(of: tab, in: ws)
            // セッション名が無い agent はサイドバーと同じく名前を空にする。タブは右端のタグで分かる
            let title = agent.label(paneTitle: pane.title) ?? ""
            var keywords = [spaceName(ws), tabName, agent.kind.rawValue, stateWord(agent.state)]
            if agent.kind == .other, let app = agent.app { keywords.insert(app, at: 3) }
            if !title.isEmpty { keywords.insert(title, at: 0) }
            if pane.pinned { keywords.append("pinned") }
            result.append(PaletteItem(target: .agent(ref), title: title, keywords: keywords, agentState: agent.state))
        }
        return result
    }

    public static func filter(_ items: [PaletteItem], query: String) -> [PaletteItem] {
        let words = words(of: query)
        guard !words.isEmpty else { return items }
        return items.filter { item in
            words.allSatisfy { word in
                item.keywords.contains { $0.range(of: word, options: .caseInsensitive) != nil }
            }
        }
    }

    public static func step(_ index: Int, by delta: Int, count: Int) -> Int {
        guard count > 0 else { return 0 }
        return (index + delta).wrapped(to: count)
    }

    public static func stateWord(_ state: AgentState?) -> String {
        switch state {
        case .blocked: return "needs you"
        case .done: return "done"
        case .working: return "working"
        case .idle, .unknown, nil: return "idle"
        }
    }

    private static func tilde(_ path: String, home: String) -> String {
        var h = home
        while h.hasSuffix("/") { h.removeLast() }
        guard !h.isEmpty else { return path }
        if path == h { return "~" }
        if path.hasPrefix(h + "/") { return "~" + path.dropFirst(h.count) }
        return path
    }
}

public struct PaletteSection: Equatable, Sendable {
    public enum Kind: Equatable, Sendable { case needsYou, done, recent, spaces, agents }

    public let kind: Kind
    public let items: [PaletteItem]

    public init(kind: Kind, items: [PaletteItem]) {
        self.kind = kind
        self.items = items
    }

    public var title: String {
        switch kind {
        case .needsYou: "Needs you"
        case .done: "Done"
        case .recent: "Recent"
        case .spaces: "Spaces"
        case .agents: "Agents"
        }
    }
}

/// 直近に移動した場所。新しい順で、同じ場所は 1 つだけ。保存はしない
public struct RecentTargets: Equatable, Sendable {
    public static let limit = 20
    public private(set) var targets: [PaletteTarget] = []

    public init() {}

    public mutating func note(_ target: PaletteTarget) {
        targets.removeAll { $0 == target }
        targets.insert(target, at: 0)
        if targets.count > Self.limit { targets.removeLast(targets.count - Self.limit) }
    }

    /// 今いる場所。フォーカスペインに agent がいればその agent、いなければ space
    public static func current(of state: SessionState) -> PaletteTarget {
        let ws = state.activeWorkspace
        let pane = state.focusedPane
        if pane.agent != nil {
            return .agent(AgentRef(workspaceID: ws.id, tabID: state.activeTab.id, paneID: pane.id))
        }
        return .space(ws.id)
    }
}

extension CommandPalette {
    /// query が空なら、状態が変わって返事や確認を待つ agent(Needs you / Done)、Recent(新しい順、存在するものだけ)、
    /// 残りの Spaces / Agents の順。空でなければ絞り込んだ Spaces / Agents だけ。候補の無い節は入れない
    public static func sections(_ items: [PaletteItem], query: String, recent: [PaletteTarget]) -> [PaletteSection] {
        var sections: [PaletteSection] = []
        let rest: [PaletteItem]
        if words(of: query).isEmpty {
            // 通知が来た直後に ⌘E → Return で飛べるよう、Recent より上に置く。並びは Agents 節(新しい順)のまま
            var shown = Set<PaletteTarget>()
            for (kind, state) in [(PaletteSection.Kind.needsYou, AgentState.blocked), (.done, .done)] {
                let members = items.filter { $0.agentState == state }
                guard !members.isEmpty else { continue }
                sections.append(PaletteSection(kind: kind, items: members))
                shown.formUnion(members.map(\.target))
            }
            let recentItems = recent.compactMap { target in
                shown.contains(target) ? nil : items.first { $0.target == target }
            }
            if !recentItems.isEmpty { sections.append(PaletteSection(kind: .recent, items: recentItems)) }
            shown.formUnion(recentItems.map(\.target))
            rest = items.filter { !shown.contains($0.target) }
        } else {
            rest = filter(items, query: query)
        }
        let spaces = rest.filter { if case .space = $0.target { true } else { false } }
        let agents = rest.filter { if case .agent = $0.target { true } else { false } }
        if !spaces.isEmpty { sections.append(PaletteSection(kind: .spaces, items: spaces)) }
        if !agents.isEmpty { sections.append(PaletteSection(kind: .agents, items: agents)) }
        return sections
    }

    /// 開いた直後の選択。Recent の先頭が今いる場所で、その次があれば 1(一つ前の場所)。Needs you / Done が先頭で
    /// その先頭が今いる場所(自分が見ている blocked)なら、節をまたいで次があれば 1。それ以外は 0
    public static func defaultIndex(_ sections: [PaletteSection], current: PaletteTarget?) -> Int {
        guard let first = sections.first else { return 0 }
        switch first.kind {
        case .recent:
            return first.items.count >= 2 && first.items[0].target == current ? 1 : 0
        case .needsYou, .done:
            let items = sections.flatMap(\.items)
            return items.count >= 2 && items[0].target == current ? 1 : 0
        case .spaces, .agents:
            return 0
        }
    }

    static func words(of query: String) -> [Substring] {
        query.split(whereSeparator: \.isWhitespace)
    }
}
