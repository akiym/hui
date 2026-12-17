public struct SpaceDirectory: Equatable, Sendable {
    public let id: DirectoryID
    public var name: String
    public var collapsed: Bool

    public init(id: DirectoryID = DirectoryID(), name: String, collapsed: Bool = false) {
        self.id = id
        self.name = name
        self.collapsed = collapsed
    }
}

public enum SidebarNodeID: Hashable, Sendable {
    case space(WorkspaceID)
    case directory(DirectoryID)
}

public indirect enum SidebarNode: Equatable, Sendable {
    case space(WorkspaceID)
    case directory(SpaceDirectory, children: [SidebarNode])

    public var id: SidebarNodeID {
        switch self {
        case .space(let id): .space(id)
        case .directory(let dir, _): .directory(dir.id)
        }
    }
}

public struct SidebarRow: Equatable, Sendable {
    public let node: SidebarNodeID
    public let depth: Int

    public init(node: SidebarNodeID, depth: Int) {
        self.node = node
        self.depth = depth
    }
}

public struct SpaceTree: Equatable, Sendable {
    public private(set) var nodes: [SidebarNode]

    public init(spaces: [WorkspaceID]) {
        nodes = spaces.map { .space($0) }
    }

    public init(nodes: [SidebarNode]) {
        self.nodes = nodes
    }

    // MARK: 参照

    public var leaves: [WorkspaceID] {
        func walk(_ nodes: [SidebarNode], into out: inout [WorkspaceID]) {
            for node in nodes {
                switch node {
                case .space(let id): out.append(id)
                case .directory(_, let children): walk(children, into: &out)
                }
            }
        }
        var out: [WorkspaceID] = []
        walk(nodes, into: &out)
        return out
    }

    public var rows: [SidebarRow] {
        func walk(_ nodes: [SidebarNode], depth: Int, into out: inout [SidebarRow]) {
            for node in nodes {
                out.append(SidebarRow(node: node.id, depth: depth))
                if case .directory(let dir, let children) = node, !dir.collapsed {
                    walk(children, depth: depth + 1, into: &out)
                }
            }
        }
        var out: [SidebarRow] = []
        walk(nodes, depth: 0, into: &out)
        return out
    }

    public func isVisible(_ space: WorkspaceID) -> Bool {
        guard let path = path(to: .space(space)) else { return false }
        return !path.contains { directory($0)?.collapsed == true }
    }

    public func directory(_ id: DirectoryID) -> SpaceDirectory? {
        find(id)?.directory
    }

    public func contains(_ node: SidebarNodeID) -> Bool {
        path(to: node) != nil
    }

    public func parent(of node: SidebarNodeID) -> DirectoryID? {
        path(to: node)?.last
    }

    public func ancestors(of node: SidebarNodeID) -> [DirectoryID] {
        (path(to: node) ?? []).reversed()
    }

    /// dir が node 自身かその配下。ディレクトリを自分の中へは動かせない
    public func isSelfOrInside(_ dir: DirectoryID, of node: SidebarNodeID) -> Bool {
        guard case .directory(let moving) = node else { return false }
        return dir == moving || ancestors(of: .directory(dir)).contains(moving)
    }

    public func children(of parent: DirectoryID?) -> [SidebarNodeID] {
        guard let parent else { return nodes.map(\.id) }
        return find(parent)?.children.map(\.id) ?? []
    }

    // MARK: 変更

    public mutating func insertSpace(_ id: WorkspaceID, in parent: DirectoryID?, at index: Int) {
        guard !contains(.space(id)) else { return }
        // 未知の parent で捨てると space が木から消えて workspaces と leaves がずれるので最上位末尾に退避する
        if !insert(.space(id), in: parent, at: index) {
            _ = insert(.space(id), in: nil, at: Int.max)
        }
    }

    public mutating func removeSpace(_ id: WorkspaceID) {
        _ = Self.remove(.space(id), from: &nodes)
    }

    public mutating func wrap(_ space: WorkspaceID, in directory: SpaceDirectory) {
        guard !contains(.directory(directory.id)) else { return }
        Self.replace(.space(space), in: &nodes) { [.directory(directory, children: [$0])] }
    }

    public mutating func createDirectory(_ directory: SpaceDirectory, in parent: DirectoryID?) {
        guard !contains(.directory(directory.id)) else { return }
        _ = insert(.directory(directory, children: []), in: parent, at: Int.max)
    }

    public mutating func rename(_ id: DirectoryID, to name: String) {
        guard !name.isEmpty else { return }
        update(id) { $0.name = name }
    }

    public mutating func toggle(_ id: DirectoryID) {
        update(id) { $0.collapsed.toggle() }
    }

    public mutating func dissolve(_ id: DirectoryID) {
        Self.replace(.directory(id), in: &nodes) { node in
            if case .directory(_, let children) = node { return children }
            return [node]
        }
    }

    @discardableResult
    public mutating func delete(_ id: DirectoryID) -> Bool {
        guard let kids = find(id)?.children, kids.isEmpty else { return false }
        _ = Self.remove(.directory(id), from: &nodes)
        return true
    }

    @discardableResult
    public mutating func move(_ node: SidebarNodeID, to parent: DirectoryID?, at index: Int) -> Bool {
        guard contains(node) else { return false }
        if let parent {
            guard contains(.directory(parent)) else { return false }
            // 取り外した後では子孫かどうか分からないので先に拒否する
            if isSelfOrInside(parent, of: node) { return false }
        }
        guard let taken = Self.remove(node, from: &nodes) else { return false }
        return insert(taken, in: parent, at: index)
    }

    public mutating func reveal(_ space: WorkspaceID) {
        for id in ancestors(of: .space(space)) {
            update(id) { $0.collapsed = false }
        }
    }

    // MARK: 内部

    /// 最上位から node の直接の親までのディレクトリ(外側が先)。最上位なら空、無ければ nil。
    private func path(to target: SidebarNodeID) -> [DirectoryID]? {
        func walk(_ nodes: [SidebarNode], _ acc: [DirectoryID]) -> [DirectoryID]? {
            for node in nodes {
                if node.id == target { return acc }
                if case .directory(let dir, let children) = node,
                    let found = walk(children, acc + [dir.id])
                {
                    return found
                }
            }
            return nil
        }
        return walk(nodes, [])
    }

    private func find(_ id: DirectoryID) -> (directory: SpaceDirectory, children: [SidebarNode])? {
        func walk(_ nodes: [SidebarNode]) -> (SpaceDirectory, [SidebarNode])? {
            for node in nodes {
                if case .directory(let dir, let children) = node {
                    if dir.id == id { return (dir, children) }
                    if let found = walk(children) { return found }
                }
            }
            return nil
        }
        return walk(nodes)
    }

    /// id のディレクトリとその子を書き換える。見つからなければ false
    @discardableResult
    private mutating func modify(_ id: DirectoryID, _ body: (inout SpaceDirectory, inout [SidebarNode]) -> Void)
        -> Bool
    {
        func walk(_ nodes: inout [SidebarNode]) -> Bool {
            for i in nodes.indices {
                guard case .directory(var dir, var children) = nodes[i] else { continue }
                if dir.id == id {
                    body(&dir, &children)
                } else if !walk(&children) {
                    continue
                }
                nodes[i] = .directory(dir, children: children)
                return true
            }
            return false
        }
        return walk(&nodes)
    }

    private mutating func update(_ id: DirectoryID, _ body: (inout SpaceDirectory) -> Void) {
        modify(id) { dir, _ in body(&dir) }
    }

    private mutating func insert(_ node: SidebarNode, in parent: DirectoryID?, at index: Int) -> Bool {
        guard let parent else {
            nodes.insert(node, at: min(max(index, 0), nodes.count))
            return true
        }
        return modify(parent) { _, children in
            children.insert(node, at: min(max(index, 0), children.count))
        }
    }

    private static func remove(_ target: SidebarNodeID, from nodes: inout [SidebarNode]) -> SidebarNode? {
        if let i = nodes.firstIndex(where: { $0.id == target }) {
            return nodes.remove(at: i)
        }
        for i in nodes.indices {
            guard case .directory(let dir, var children) = nodes[i] else { continue }
            if let taken = remove(target, from: &children) {
                nodes[i] = .directory(dir, children: children)
                return taken
            }
        }
        return nil
    }

    private static func replace(
        _ target: SidebarNodeID,
        in nodes: inout [SidebarNode],
        with make: (SidebarNode) -> [SidebarNode]
    ) {
        if let i = nodes.firstIndex(where: { $0.id == target }) {
            nodes.replaceSubrange(i...i, with: make(nodes[i]))
            return
        }
        for i in nodes.indices {
            guard case .directory(let dir, var children) = nodes[i] else { continue }
            let before = children
            replace(target, in: &children, with: make)
            if children != before {
                nodes[i] = .directory(dir, children: children)
                return
            }
        }
    }
}
