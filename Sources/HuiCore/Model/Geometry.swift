import Foundation

/// 原点は左上、y は下向き。
public struct Rect: Equatable, Sendable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    var maxX: Double { x + width }
    var maxY: Double { y + height }
    var midX: Double { x + width / 2 }
    var midY: Double { y + height / 2 }

    /// 重ならなければ nil
    func intersection(_ other: Rect) -> Rect? {
        let x0 = max(x, other.x)
        let y0 = max(y, other.y)
        let x1 = min(maxX, other.maxX)
        let y1 = min(maxY, other.maxY)
        guard x1 - x0 > 0, y1 - y0 > 0 else { return nil }
        return Rect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
    }
}

public enum Direction: Sendable {
    case left, down, up, right
}

public struct Divider: Equatable, Sendable {
    public let path: SplitPath
    public let axis: SplitAxis
    public let rect: Rect
    /// この分割全体(first + ディバイダ + second)の矩形
    public let splitRect: Rect

    public init(path: SplitPath, axis: SplitAxis, rect: Rect, splitRect: Rect) {
        self.path = path
        self.axis = axis
        self.rect = rect
        self.splitRect = splitRect
    }

    /// ディバイダを (x, y) まで引いたときの first の比率。範囲には収めない。分割にディバイダの分しか幅が無ければ nil
    public func ratio(atX x: Double, y: Double) -> Double? {
        let ratio =
            switch axis {
            case .horizontal: (x - splitRect.x) / (splitRect.width - rect.width)
            case .vertical: (y - splitRect.y) / (splitRect.height - rect.height)
            }
        return ratio.isFinite ? ratio : nil
    }
}

public struct Layout: Equatable, Sendable {
    public let panes: [PaneID: Rect]
    public let dividers: [Divider]

    public init(panes: [PaneID: Rect], dividers: [Divider]) {
        self.panes = panes
        self.dividers = dividers
    }
}

public enum Geometry {
    public static func layout(_ tree: SplitTree, in bounds: Rect, dividerThickness: Double) -> Layout {
        var panes: [PaneID: Rect] = [:]
        var dividers: [Divider] = []
        place(tree, in: bounds, thickness: dividerThickness, path: [], panes: &panes, dividers: &dividers)
        return Layout(panes: panes, dividers: dividers)
    }

    private static func place(
        _ tree: SplitTree, in rect: Rect, thickness: Double, path: SplitPath,
        panes: inout [PaneID: Rect], dividers: inout [Divider]
    ) {
        switch tree {
        case .leaf(let id):
            panes[id] = rect
        case .split(let axis, let ratio, let first, let second):
            let firstRect: Rect
            let dividerRect: Rect
            let secondRect: Rect
            switch axis {
            case .horizontal:
                let w = max(0, rect.width - thickness) * ratio
                firstRect = Rect(x: rect.x, y: rect.y, width: w, height: rect.height)
                dividerRect = Rect(x: rect.x + w, y: rect.y, width: thickness, height: rect.height)
                secondRect = Rect(
                    x: rect.x + w + thickness, y: rect.y,
                    width: max(0, rect.width - w - thickness), height: rect.height)
            case .vertical:
                let h = max(0, rect.height - thickness) * ratio
                firstRect = Rect(x: rect.x, y: rect.y, width: rect.width, height: h)
                dividerRect = Rect(x: rect.x, y: rect.y + h, width: rect.width, height: thickness)
                secondRect = Rect(
                    x: rect.x, y: rect.y + h + thickness,
                    width: rect.width, height: max(0, rect.height - h - thickness))
            }
            dividers.append(Divider(path: path, axis: axis, rect: dividerRect, splitRect: rect))
            place(first, in: firstRect, thickness: thickness, path: path + [.first], panes: &panes, dividers: &dividers)
            place(
                second, in: secondRect, thickness: thickness, path: path + [.second], panes: &panes, dividers: &dividers
            )
        }
    }

    /// recent はフォーカスした順(最後が最新)。隣接する候補のうち recent で最も新しいものを選び、
    /// recent に候補が無ければ重なり → 中心の近さ → 左上の順で選ぶ
    public static func neighbor(of pane: PaneID, direction: Direction, in layout: Layout, recent: [PaneID] = [])
        -> PaneID?
    {
        guard let from = layout.panes[pane] else { return nil }
        let eps = 1e-6
        let gapLimit = (layout.dividers.map { min($0.rect.width, $0.rect.height) }.max() ?? 0) + eps
        let minOverlap = 1.0

        var best: (id: PaneID, rect: Rect, overlap: Double, distance: Double)?
        var candidates: Set<PaneID> = []
        for (id, r) in layout.panes where id != pane {
            let gap: Double
            let overlap: Double
            let distance: Double
            switch direction {
            case .right: gap = r.x - from.maxX
            case .left: gap = from.x - r.maxX
            case .down: gap = r.y - from.maxY
            case .up: gap = from.y - r.maxY
            }
            switch direction {
            case .left, .right:
                overlap = min(from.maxY, r.maxY) - max(from.y, r.y)
                distance = abs(r.midY - from.midY)
            case .up, .down:
                overlap = min(from.maxX, r.maxX) - max(from.x, r.x)
                distance = abs(r.midX - from.midX)
            }
            guard gap >= -eps, gap <= gapLimit, overlap >= minOverlap else { continue }
            candidates.insert(id)

            if let b = best {
                if overlap > b.overlap + eps {
                    best = (id, r, overlap, distance)
                    continue
                }
                if overlap < b.overlap - eps { continue }
                if distance < b.distance - eps {
                    best = (id, r, overlap, distance)
                    continue
                }
                if distance > b.distance + eps { continue }
                // Dictionary の列挙順に依存しないよう、完全な同点は左上側を採る
                if (r.y, r.x) < (b.rect.y, b.rect.x) { best = (id, r, overlap, distance) }
            } else {
                best = (id, r, overlap, distance)
            }
        }
        return recent.last(where: candidates.contains) ?? best?.id
    }

    /// フォーカスペインの辺に接するディバイダごとに、ペインに接している区間を返す(キーは Divider.path)。
    /// 区間は辺に沿って両端を太さぶん伸ばしてからディバイダの矩形で切る。縦横の区間が出会う角の 1 マスを
    /// 埋めるためで、隣のディバイダの矩形には食い込まないので重ならない。
    /// ペインが 2 つだけのときはどちらにフォーカスがあっても線全体に接して見分けがつかないので、
    /// 先のペイン(左 / 上)なら線の始まり側、後のペインなら終わり側の半分だけにする。3 つ以上なら
    /// 接する区間の組み合わせがペインごとに違うのでそのままでよい。
    public static func focusedDividerSegments(of pane: PaneID, in layout: Layout) -> [SplitPath: Rect] {
        guard let p = layout.panes[pane] else { return [:] }
        let eps = 1e-6
        if layout.panes.count == 2, let divider = layout.dividers.first {
            let d = divider.rect
            switch divider.axis {
            case .horizontal:
                let half = d.height / 2
                let y = abs(p.maxX - d.x) < eps ? d.y : d.y + half
                return [divider.path: Rect(x: d.x, y: y, width: d.width, height: half)]
            case .vertical:
                let half = d.width / 2
                let x = abs(p.maxY - d.y) < eps ? d.x : d.x + half
                return [divider.path: Rect(x: x, y: d.y, width: half, height: d.height)]
            }
        }
        var result: [SplitPath: Rect] = [:]
        for divider in layout.dividers {
            let d = divider.rect
            switch divider.axis {
            case .horizontal:
                guard abs(p.maxX - d.x) < eps || abs(p.x - d.maxX) < eps,
                    min(p.maxY, d.maxY) - max(p.y, d.y) > eps
                else { continue }
                let t = d.width
                result[divider.path] = Rect(x: d.x, y: p.y - t, width: t, height: p.height + 2 * t).intersection(d)
            case .vertical:
                guard abs(p.maxY - d.y) < eps || abs(p.y - d.maxY) < eps,
                    min(p.maxX, d.maxX) - max(p.x, d.x) > eps
                else { continue }
                let t = d.height
                result[divider.path] = Rect(x: p.x - t, y: d.y, width: p.width + 2 * t, height: t).intersection(d)
            }
        }
        return result
    }
}
