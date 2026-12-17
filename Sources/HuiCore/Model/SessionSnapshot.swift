import Foundation

public struct PaneSnapshot: Codable, Equatable, Sendable {
    public var cwd: String
    /// true のときだけ書く。
    public var pinned: Bool?

    public init(cwd: String, pinned: Bool? = nil) {
        self.cwd = cwd
        self.pinned = pinned
    }
}

public indirect enum TreeSnapshot: Codable, Equatable, Sendable {
    case pane(UUID)
    case split(axis: SplitAxis, ratio: Double, first: TreeSnapshot, second: TreeSnapshot)

    public var panes: [UUID] {
        switch self {
        case .pane(let id): return [id]
        case .split(_, _, let first, let second): return first.panes + second.panes
        }
    }

    init(_ tree: SplitTree) {
        switch tree {
        case .leaf(let id):
            self = .pane(id.uuid)
        case .split(let axis, let ratio, let first, let second):
            self = .split(axis: axis, ratio: ratio, first: TreeSnapshot(first), second: TreeSnapshot(second))
        }
    }

    var splitTree: SplitTree {
        switch self {
        case .pane(let id):
            return .leaf(PaneID(uuid: id))
        case .split(let axis, let ratio, let first, let second):
            return .split(axis: axis, ratio: ratio, first: first.splitTree, second: second.splitTree)
        }
    }

    private enum CodingKeys: String, CodingKey {
        case pane, split, ratio, first, second
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        if let id = try c.decodeIfPresent(UUID.self, forKey: .pane) {
            self = .pane(id)
        } else {
            self = .split(
                axis: try c.decode(SplitAxis.self, forKey: .split),
                ratio: try c.decode(Double.self, forKey: .ratio),
                first: try c.decode(TreeSnapshot.self, forKey: .first),
                second: try c.decode(TreeSnapshot.self, forKey: .second))
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .pane(let id):
            try c.encode(id, forKey: .pane)
        case .split(let axis, let ratio, let first, let second):
            try c.encode(axis, forKey: .split)
            try c.encode(ratio, forKey: .ratio)
            try c.encode(first, forKey: .first)
            try c.encode(second, forKey: .second)
        }
    }
}

public struct TabSnapshot: Codable, Equatable, Sendable {
    public var name: String?
    public var focused: UUID
    public var zoomed: UUID?
    public var tree: TreeSnapshot

    public init(name: String?, focused: UUID, zoomed: UUID?, tree: TreeSnapshot) {
        self.name = name
        self.focused = focused
        self.zoomed = zoomed
        self.tree = tree
    }
}

public struct WorkspaceSnapshot: Codable, Equatable, Sendable {
    public var cwd: String
    public var customName: String?
    public var activeTab: Int
    public var tabs: [TabSnapshot]

    public init(cwd: String, customName: String? = nil, activeTab: Int = 0, tabs: [TabSnapshot]) {
        self.cwd = cwd
        self.customName = customName
        self.activeTab = activeTab
        self.tabs = tabs
    }

    private enum CodingKeys: String, CodingKey {
        case cwd
        case customName = "name"
        case activeTab = "active_tab"
        case tabs
    }
}

/// サイドバーの 1 項目。キーで見分ける(`items` があればディレクトリ、無ければ space)。
public indirect enum SidebarItemSnapshot: Codable, Equatable, Sendable {
    case space(WorkspaceSnapshot)
    case directory(name: String, collapsed: Bool, items: [SidebarItemSnapshot])

    private enum CodingKeys: String, CodingKey {
        case name, collapsed, items
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        if c.contains(.items) {
            self = .directory(
                name: try c.decode(String.self, forKey: .name),
                collapsed: try c.decodeIfPresent(Bool.self, forKey: .collapsed) ?? false,
                items: try c.decode([SidebarItemSnapshot].self, forKey: .items))
        } else {
            self = .space(try decoder.singleValueContainer().decode(WorkspaceSnapshot.self))
        }
    }

    public func encode(to encoder: Encoder) throws {
        switch self {
        case .space(let workspace):
            var c = encoder.singleValueContainer()
            try c.encode(workspace)
        case .directory(let name, let collapsed, let items):
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(name, forKey: .name)
            try c.encode(collapsed, forKey: .collapsed)
            try c.encode(items, forKey: .items)
        }
    }

    var leaves: [WorkspaceSnapshot] {
        switch self {
        case .space(let workspace): return [workspace]
        case .directory(_, _, let items): return items.flatMap(\.leaves)
        }
    }
}

public enum SessionSnapshotError: Error, Equatable {
    case unsupportedVersion(Int)
}

/// 再起動時に復元するワークスペース・タブ・分割・ペイン ID の保存形。
public struct SessionSnapshot: Codable, Equatable, Sendable {
    public static let currentVersion = 3

    public var version: Int
    public var items: [SidebarItemSnapshot]
    /// `items` の葉を深さ優先で並べたもの。`activeIndex` はこの並びの添字。
    public var workspaces: [WorkspaceSnapshot] { items.flatMap(\.leaves) }
    public var activeIndex: Int
    /// キーは PaneID の uuidString。
    public var panes: [String: PaneSnapshot]
    /// ウィンドウの位置と大きさ。NSWindow の frameDescriptor(画面の情報を含む文字列)をそのまま持つ。
    /// 無ければ従来どおり既定の大きさで中央に出す。
    public var window: String?

    public init(
        items: [SidebarItemSnapshot], activeIndex: Int, panes: [String: PaneSnapshot],
        window: String? = nil
    ) {
        version = Self.currentVersion
        self.window = window
        self.items = items
        self.activeIndex = activeIndex
        self.panes = panes
    }

    public init(
        workspaces: [WorkspaceSnapshot], activeIndex: Int, panes: [String: PaneSnapshot],
        window: String? = nil
    ) {
        self.init(
            items: workspaces.map { .space($0) }, activeIndex: activeIndex, panes: panes,
            window: window)
    }

    public init(state: SessionState, window: String? = nil) {
        version = Self.currentVersion
        self.window = window
        activeIndex = state.workspaces.firstIndex { $0.id == state.activeWorkspaceID } ?? 0
        func item(_ node: SidebarNode) -> SidebarItemSnapshot? {
            switch node {
            case .space(let id):
                guard let ws = state.workspace(id) else { return nil }
                return .space(
                    WorkspaceSnapshot(
                        cwd: state.identityCwd(of: ws),
                        customName: ws.customName,
                        activeTab: ws.tabs.firstIndex { $0.id == ws.activeTabID } ?? 0,
                        tabs: ws.tabs.map {
                            TabSnapshot(
                                name: $0.name, focused: $0.focusedPaneID.uuid,
                                zoomed: $0.zoomedPaneID?.uuid, tree: TreeSnapshot($0.tree))
                        }))
            case .directory(let dir, let children):
                return .directory(
                    name: dir.name, collapsed: dir.collapsed, items: children.compactMap(item))
            }
        }
        items = state.tree.nodes.compactMap(item)
        panes = Dictionary(
            uniqueKeysWithValues: state.panes.map {
                ($0.key.uuid.uuidString, PaneSnapshot(cwd: $0.value.cwd, pinned: $0.value.pinned ? true : nil))
            })
    }

    private struct VersionProbe: Decodable {
        var version: Int
    }

    private struct V2: Decodable {
        var workspaces: [WorkspaceSnapshot]
        var active: Int
        var panes: [String: PaneSnapshot]
        var window: String?
    }

    public static func decode(_ data: Data) throws -> SessionSnapshot {
        let decoder = JSONDecoder()
        switch try decoder.decode(VersionProbe.self, from: data).version {
        case 2:
            let v2 = try decoder.decode(V2.self, from: data)
            return SessionSnapshot(
                workspaces: v2.workspaces, activeIndex: v2.active, panes: v2.panes,
                window: v2.window)
        case 3:
            return try decoder.decode(SessionSnapshot.self, from: data)
        case let other:
            throw SessionSnapshotError.unsupportedVersion(other)
        }
    }

    public func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes]
        return try encoder.encode(self)
    }

    /// 使えないワークスペースを除く。アクティブが除かれた場合は、残った中で直前のものへ寄せる。
    public func keeping(_ isUsable: (String) -> Bool) -> SessionSnapshot {
        let total = workspaces.count
        let active = (0..<total).contains(activeIndex) ? activeIndex : 0
        var index = 0
        var kept = 0
        var newActive = 0
        var keptWorkspaces: [WorkspaceSnapshot] = []
        func filter(_ items: [SidebarItemSnapshot]) -> [SidebarItemSnapshot] {
            items.compactMap { item in
                switch item {
                case .space(let workspace):
                    defer { index += 1 }
                    guard isUsable(workspace.cwd) else { return nil }
                    if index <= active { newActive = kept }
                    kept += 1
                    keptWorkspaces.append(workspace)
                    return item
                case .directory(let name, let collapsed, let children):
                    return .directory(name: name, collapsed: collapsed, items: filter(children))
                }
            }
        }
        let keptItems = filter(items)
        let referenced = Set(keptWorkspaces.flatMap { $0.tabs.flatMap { $0.tree.panes.map(\.uuidString) } })
        return SessionSnapshot(
            items: keptItems, activeIndex: newActive,
            panes: panes.filter { referenced.contains($0.key) }, window: window)
    }

    private enum CodingKeys: String, CodingKey {
        case version
        case items
        case activeIndex = "active"
        case panes
        case window
    }
}
