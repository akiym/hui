import Foundation

public struct SidebarDropRow: Equatable, Sendable {
    public let node: SidebarNodeID
    public let depth: Int
    public let minY: Double
    public let maxY: Double

    public init(node: SidebarNodeID, depth: Int, minY: Double, maxY: Double) {
        self.node = node
        self.depth = depth
        self.minY = minY
        self.maxY = maxY
    }
}

public enum SidebarDropTarget: Equatable, Sendable {
    case into(DirectoryID)
    /// index は `SpaceTree.move` に渡す、掴んだ要素を取り除いた後の位置
    case gap(parent: DirectoryID?, index: Int, depth: Int, lineY: Double)
}

public enum SidebarDrop {
    /// rows は見えている行を上から順に。並びが変わらない・無効な位置は nil
    public static func target(
        rows: [SidebarDropRow], dragging: SidebarNodeID, y: Double, tree: SpaceTree
    ) -> SidebarDropTarget? {
        guard !rows.isEmpty else { return nil }

        // 中央帯に入った行があれば「中へ」で確定させ、隙間の判定には落とさない
        for row in rows {
            guard case .directory(let dir) = row.node else { continue }
            let quarter = (row.maxY - row.minY) / 4
            guard y >= row.minY + quarter, y < row.maxY - quarter else { continue }
            if tree.isSelfOrInside(dir, of: dragging) { return nil }
            if tree.children(of: dir).last == dragging { return nil }
            return .into(dir)
        }

        let k = DragReorder.insertionIndex(centers: rows.map { ($0.minY + $0.maxY) / 2 }, position: y)
        let parent: DirectoryID?
        var insertion: Int
        let depth: Int
        let lineY: Double
        if k < rows.count {
            let row = rows[k]
            parent = tree.parent(of: row.node)
            guard let i = tree.children(of: parent).firstIndex(of: row.node) else { return nil }
            insertion = i
            depth = row.depth
            lineY = row.minY
        } else {
            parent = nil
            insertion = tree.children(of: nil).count
            depth = 0
            lineY = rows[rows.count - 1].maxY
        }

        if let parent, tree.isSelfOrInside(parent, of: dragging) { return nil }
        if tree.parent(of: dragging) == parent {
            guard let source = tree.children(of: parent).firstIndex(of: dragging),
                let adjusted = DragReorder.destination(insertion: insertion, source: source)
            else { return nil }
            insertion = adjusted
        }
        return .gap(parent: parent, index: insertion, depth: depth, lineY: lineY)
    }
}
