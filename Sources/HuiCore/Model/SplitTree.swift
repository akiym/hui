import Foundation

public enum SplitAxis: String, Codable, Sendable {
    /// 左右に並ぶ(右に分割)
    case horizontal
    /// 上下に並ぶ(下に分割)
    case vertical
}

public enum SplitSide: Sendable {
    case first, second
}

public typealias SplitPath = [SplitSide]

public indirect enum SplitTree: Equatable, Sendable {
    case leaf(PaneID)
    case split(axis: SplitAxis, ratio: Double, first: SplitTree, second: SplitTree)

    public var panes: [PaneID] {
        switch self {
        case .leaf(let id): return [id]
        case .split(_, _, let first, let second): return first.panes + second.panes
        }
    }

    public func contains(_ pane: PaneID) -> Bool {
        panes.contains(pane)
    }

    public func inserting(_ newPane: PaneID, splitting pane: PaneID, axis: SplitAxis) -> SplitTree? {
        switch self {
        case .leaf(let id):
            guard id == pane else { return nil }
            return .split(axis: axis, ratio: 0.5, first: .leaf(pane), second: .leaf(newPane))
        case .split(let a, let ratio, let first, let second):
            if let f = first.inserting(newPane, splitting: pane, axis: axis) {
                return .split(axis: a, ratio: ratio, first: f, second: second)
            }
            if let s = second.inserting(newPane, splitting: pane, axis: axis) {
                return .split(axis: a, ratio: ratio, first: first, second: s)
            }
            return nil
        }
    }

    public func removing(_ pane: PaneID) -> SplitTree? {
        switch self {
        case .leaf(let id):
            return id == pane ? nil : self
        case .split(let axis, let ratio, let first, let second):
            guard let f = first.removing(pane) else { return second }
            guard let s = second.removing(pane) else { return first }
            return .split(axis: axis, ratio: ratio, first: f, second: s)
        }
    }

    public func swapping(_ a: PaneID, _ b: PaneID) -> SplitTree {
        switch self {
        case .leaf(let id):
            if id == a { return .leaf(b) }
            if id == b { return .leaf(a) }
            return self
        case .split(let axis, let ratio, let first, let second):
            return .split(
                axis: axis, ratio: ratio,
                first: first.swapping(a, b), second: second.swapping(a, b))
        }
    }

    public func settingRatio(_ ratio: Double, at path: SplitPath) -> SplitTree {
        guard case .split(let axis, let old, let first, let second) = self else { return self }
        guard let head = path.first else {
            return .split(axis: axis, ratio: min(max(ratio, 0.1), 0.9), first: first, second: second)
        }
        let rest = Array(path.dropFirst())
        switch head {
        case .first:
            return .split(axis: axis, ratio: old, first: first.settingRatio(ratio, at: rest), second: second)
        case .second:
            return .split(axis: axis, ratio: old, first: first, second: second.settingRatio(ratio, at: rest))
        }
    }

    public func path(to pane: PaneID) -> SplitPath? {
        switch self {
        case .leaf(let id):
            return id == pane ? [] : nil
        case .split(_, _, let first, let second):
            if let p = first.path(to: pane) { return [.first] + p }
            if let p = second.path(to: pane) { return [.second] + p }
            return nil
        }
    }
}
