/// タブバーでペインを落とせる的
public enum TabDropTarget: Hashable, Sendable {
    case tab(TabID)
    case newTab
}

/// タブの上に留まったらそのタブへ切り替える判定。時刻は秒
public struct SpringLoad: Equatable, Sendable {
    public static let delay: Double = 0.5

    /// 待っているタブと、待ち始めた時刻(秒)
    public private(set) var pendingTab: TabID?
    public private(set) var pendingSince: Double?

    public init() {}

    /// hover を now 時点の状態として記録し、切り替えるべきタブがあれば返す(返したら待ちは消える)。
    /// アクティブなタブ・newTab・nil では待たない。別のタブに移ると待ち直す
    public mutating func update(hover: TabDropTarget?, activeTab: TabID, now: Double) -> TabID? {
        guard case .tab(let id) = hover, id != activeTab else {
            clear()
            return nil
        }
        if pendingTab == id, let since = pendingSince {
            guard now - since >= Self.delay else { return nil }
            clear()
            return id
        }
        pendingTab = id
        pendingSince = now
        return nil
    }

    private mutating func clear() {
        pendingTab = nil
        pendingSince = nil
    }
}
