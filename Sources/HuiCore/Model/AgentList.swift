// 一覧の節の分け方と経過時間の表記は herdr-app の defaults/mods/agents/main.js から移植(Apache-2.0、NOTICE 参照)
import Foundation

public enum AgentGroupKind: Hashable, Sendable { case pinned, needsYou, done, working, idle }

public struct AgentGroup: Equatable, Sendable {
    public var kind: AgentGroupKind
    public var refs: [AgentRef]
}

extension SessionState {
    /// 全ペインの agent 状態の最大。agent がいなければ .unknown
    public var agentRollup: AgentState {
        panes.values.compactMap { $0.agent?.state }.max() ?? .unknown
    }

    /// 表示する節の並び。Pinned と優先度順の節
    public var agentGroups: [AgentGroup] {
        let refs = agentRefs
        let pinned = refs.filter { panes[$0.paneID]?.pinned == true }
        let rest = refs.filter { panes[$0.paneID]?.pinned != true }
        var groups: [AgentGroup] = []
        if !pinned.isEmpty { groups.append(AgentGroup(kind: .pinned, refs: pinned)) }
        let order: [(AgentGroupKind, [AgentState])] = [
            (.needsYou, [.blocked]), (.done, [.done]), (.working, [.working]), (.idle, [.idle, .unknown]),
        ]
        for (kind, states) in order {
            let members = rest.filter { states.contains(panes[$0.paneID]?.agent?.state ?? .unknown) }
            guard !members.isEmpty else { continue }
            groups.append(AgentGroup(kind: kind, refs: newestFirst(members)))
        }
        return groups
    }

    /// agentGroups を平らにした順。next_agent / previous_agent が使う
    public var agentOrder: [AgentRef] {
        agentGroups.flatMap(\.refs)
    }

    // sort は安定とは限らないので、木の順を添字で保つ
    private func newestFirst(_ refs: [AgentRef]) -> [AgentRef] {
        refs.enumerated().sorted { l, r in
            let ls = panes[l.element.paneID]?.agent?.since
            let rs = panes[r.element.paneID]?.agent?.since
            switch (ls, rs) {
            case (let a?, let b?) where a != b: return a > b
            case (_?, nil): return true
            case (nil, _?): return false
            default: return l.offset < r.offset
            }
        }.map(\.element)
    }
}

public enum ElapsedTime {
    public static func label(_ seconds: TimeInterval) -> String {
        switch seconds {
        case ..<60: return "<1m"
        case ..<3600: return "\(Int(seconds) / 60)m"
        case ..<86400: return "\(Int(seconds) / 3600)h"
        default: return "\(Int(seconds) / 86400)d"
        }
    }
}
