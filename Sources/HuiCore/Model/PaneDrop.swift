public enum PaneDropZone: Equatable, Sendable {
    case swap
    case edge(Direction)
}

public enum PaneDrop {
    /// rect(落とす先)の中の点。y は下向き(Geometry と同じ)
    public static func zone(x: Double, y: Double, in rect: Rect) -> PaneDropZone {
        // 角では辺までの距離を幅・高さで割った相対値で比べる。幅と高さが違っても縦横を公平に扱うため
        let candidates: [(Direction, Double, Double)] = [
            (.left, x - rect.x, rect.width),
            (.right, rect.x + rect.width - x, rect.width),
            (.up, y - rect.y, rect.height),
            (.down, rect.y + rect.height - y, rect.height),
        ]
        var best: (Direction, Double)?
        for (direction, distance, size) in candidates where size > 0 && distance < size / 4 {
            let relative = distance / size
            if best == nil || relative < best!.1 { best = (direction, relative) }
        }
        return best.map { .edge($0.0) } ?? .swap
    }
}

extension SplitTree {
    /// pane を外し、target の edge 側に置く。pane == target か、どちらかが木に無いと nil
    public func moving(_ pane: PaneID, beside target: PaneID, edge: Direction) -> SplitTree? {
        guard pane != target, contains(pane), contains(target) else { return nil }
        return removing(pane)?.placing(pane, beside: target, edge: edge)
    }

    /// 木に無い pane を target の edge 側に置く(target の葉を比率 0.5 の分割にする)。target が無いか pane が既にあれば nil
    public func placing(_ pane: PaneID, beside target: PaneID, edge: Direction) -> SplitTree? {
        guard contains(target), !contains(pane) else { return nil }
        let axis: SplitAxis = (edge == .left || edge == .right) ? .horizontal : .vertical
        let paneFirst = edge == .left || edge == .up
        return replacingLeaf(target) { leaf in
            .split(
                axis: axis, ratio: 0.5,
                first: paneFirst ? .leaf(pane) : leaf,
                second: paneFirst ? leaf : .leaf(pane))
        }
    }

    /// 比率を除いて同じ形か
    public func hasSameShape(as other: SplitTree) -> Bool {
        switch (self, other) {
        case (.leaf(let a), .leaf(let b)):
            return a == b
        case (.split(let axisA, _, let firstA, let secondA), .split(let axisB, _, let firstB, let secondB)):
            return axisA == axisB && firstA.hasSameShape(as: firstB) && secondA.hasSameShape(as: secondB)
        default:
            return false
        }
    }

    private func replacingLeaf(_ id: PaneID, _ body: (SplitTree) -> SplitTree) -> SplitTree {
        switch self {
        case .leaf(let p):
            return p == id ? body(self) : self
        case .split(let axis, let ratio, let first, let second):
            return .split(
                axis: axis, ratio: ratio,
                first: first.replacingLeaf(id, body), second: second.replacingLeaf(id, body))
        }
    }
}

extension SessionState {
    /// pane と target が同じワークスペースにあり、target のタブがズームしておらず(同じタブなら pane のタブも同じ)、構成が変わるときだけ変えて true。別のタブへ出る pane の元のタブはズームを外す。
    /// 別のタブなら swap は両方の木の入れ替え、edge は pane を外して target の隣に置く。終わるとアクティブなタブは target のタブ、フォーカスは pane
    @discardableResult
    public mutating func dropPane(_ pane: PaneID, on target: PaneID, zone: PaneDropZone) -> Bool {
        guard let drop = droppedTree(pane, on: target, zone: zone) else { return false }
        if drop.sourceTab == drop.targetTab {
            setTree(drop.targetTree, ofTab: drop.targetTab)
        } else {
            switch zone {
            case .swap:
                replacePane(pane, with: target, inTab: drop.sourceTab)
                replacePane(target, with: pane, inTab: drop.targetTab)
                clearZoom(ofTab: drop.sourceTab)
            case .edge:
                setTree(drop.targetTree, ofTab: drop.targetTab)
                clearZoom(ofTab: drop.sourceTab)
                releasePane(pane, fromTab: drop.sourceTab)
            }
        }
        focusPane(pane)
        return true
    }

    /// 今離したら pane が収まる矩形。変わらないなら nil。area はペイン領域。
    /// タブをまたぐときは target のタブの木で配置する
    public func dropPreview(
        _ pane: PaneID, on target: PaneID, zone: PaneDropZone,
        in area: Rect, dividerThickness: Double
    ) -> Rect? {
        guard let drop = droppedTree(pane, on: target, zone: zone) else { return nil }
        return Geometry.layout(drop.targetTree, in: area, dividerThickness: dividerThickness).panes[pane]
    }

    /// pane をそのタブから外し、pane だけのタブをワークスペースの末尾に足してアクティブにする。pane がタブの唯一のペインなら何もせず false
    @discardableResult
    public mutating func movePaneToNewTab(_ pane: PaneID) -> Bool {
        guard let source = tab(containing: pane), source.tree.panes.count > 1,
            let ws = workspace(containing: pane)
        else { return false }
        appendTab(Tab(pane: pane), to: ws.id)
        releasePane(pane, fromTab: source.id)
        focusPane(pane)
        return true
    }

    private func droppedTree(_ pane: PaneID, on target: PaneID, zone: PaneDropZone)
        -> (sourceTab: TabID, targetTab: TabID, targetTree: SplitTree)?
    {
        guard pane != target else { return nil }
        for ws in workspaces {
            guard let source = ws.tabs.first(where: { $0.tree.contains(pane) }),
                let dest = ws.tabs.first(where: { $0.tree.contains(target) }),
                dest.zoomedPaneID == nil, source.id == dest.id ? source.zoomedPaneID == nil : true
            else { continue }
            let newTree: SplitTree?
            switch (zone, source.id == dest.id) {
            case (.swap, _): newTree = dest.tree.swapping(pane, target)
            case (.edge(let edge), true): newTree = dest.tree.moving(pane, beside: target, edge: edge)
            case (.edge(let edge), false): newTree = dest.tree.placing(pane, beside: target, edge: edge)
            }
            guard let newTree, source.id != dest.id || !newTree.hasSameShape(as: dest.tree) else { return nil }
            return (source.id, dest.id, newTree)
        }
        return nil
    }
}
