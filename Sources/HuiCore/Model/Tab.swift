import Foundation

public struct Tab: Equatable, Sendable {
    public let id: TabID
    public var name: String?
    public var tree: SplitTree
    public private(set) var focusedPaneID: PaneID
    public var zoomedPaneID: PaneID?
    /// フォーカスした順。同じペインは 1 回だけで、最後が今のフォーカス
    public private(set) var focusHistory: [PaneID]

    init(pane: PaneID) {
        id = TabID()
        name = nil
        tree = .leaf(pane)
        focusedPaneID = pane
        zoomedPaneID = nil
        focusHistory = [pane]
    }

    init(name: String?, tree: SplitTree, focusedPaneID: PaneID, zoomedPaneID: PaneID?) {
        id = TabID()
        self.name = name
        self.tree = tree
        self.focusedPaneID = focusedPaneID
        self.zoomedPaneID = zoomedPaneID
        focusHistory = [focusedPaneID]
    }

    mutating func focus(_ pane: PaneID) {
        focusedPaneID = pane
        forget(pane)
        focusHistory.append(pane)
    }

    /// 履歴の中で pane の位置に other を置く。pane が無ければ何もしない
    mutating func replaceInHistory(_ pane: PaneID, with other: PaneID) {
        guard focusHistory.contains(pane) else { return }
        focusHistory.removeAll { $0 == other }
        let at = focusHistory.firstIndex(of: pane)!
        focusHistory[at] = other
    }

    /// focusedPaneID は変えない。フォーカス中のペインを消すときの移り先は呼び出し側が決める
    mutating func forget(_ pane: PaneID) {
        focusHistory.removeAll { $0 == pane }
    }
}
