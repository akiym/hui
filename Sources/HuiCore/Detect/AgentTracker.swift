import Foundation

public enum AgentTransition: Equatable, Sendable {
    case request
    case done
}

public struct AgentTracker: Equatable, Sendable {
    public private(set) var state: AgentState
    /// working の後に止まったが、まだ完了と決めていない。agent はバックグラウンドの作業を待つターンの終わりに
    /// 一瞬だけ idle を報告してすぐ working に戻ることがあるので、呼び出し側が猶予を置いて settle で確定させる。
    /// その間 state は working のまま
    public private(set) var isSettling = false
    private var app: String?
    /// 今の blocked は error の報告によるもの。返答を待つ blocked と違い、見れば用が済む
    private var blockedByError = false
    /// agent は次のターンまで同じ error を報告し続けるので、見終えた error で blocked に戻さないための印
    private var errorSeen = false

    public init() {
        state = .unknown
    }

    public mutating func apply(
        _ next: AgentState, app: String? = nil, isError: Bool = false, paneIsVisibleAndFocused: Bool
    ) -> AgentTransition? {
        if next == .unknown { return nil }
        let isError = isError && next == .blocked
        if !isError { errorSeen = false }
        // 別の app が報告を始めたら前の app の working を引き継がない(見張りの working の後の agent の idle を done にしない)。
        // 片方が nil のときは app を毎回載せない報告を落とさないよう作り直さない。
        if let app {
            if let known = self.app, known != app {
                state = .unknown
                isSettling = false
                blockedByError = false
                errorSeen = false
            }
            self.app = app
        }
        let previous = state
        if next != .blocked { blockedByError = false }
        switch next {
        case .blocked:
            if isError, errorSeen { return nil }
            isSettling = false
            if isError, paneIsVisibleAndFocused, previous != .blocked {
                errorSeen = true
                state = .idle
                return .request
            }
            // 返答待ちに変わった blocked は、見ただけで消さない
            blockedByError = isError && (previous != .blocked || blockedByError)
            state = .blocked
            return previous == .blocked ? nil : .request
        case .working:
            isSettling = false
            state = .working
            return nil
        default:
            switch previous {
            case .working:
                isSettling = true
                return nil
            case .done:
                return nil
            default:
                state = .idle
                return nil
            }
        }
    }

    /// 猶予が過ぎても止まったままだったので完了にする。猶予の間に working や blocked が来ていれば何もしない
    public mutating func settle(paneIsVisibleAndFocused: Bool) -> AgentTransition? {
        guard isSettling else { return nil }
        isSettling = false
        // フォーカス中なら完了を既に見ているので done を残さない。
        state = paneIsVisibleAndFocused ? .idle : .done
        return .done
    }

    public mutating func markSeen() {
        if state == .done { state = .idle }
        if state == .blocked, blockedByError {
            state = .idle
            blockedByError = false
            errorSeen = true
        }
    }
}
