import Foundation
import HuiCore
import Observation

@MainActor
@Observable
final class CommandPaletteModel {
    var query: String = "" {
        didSet { if query != oldValue { selectedTarget = nil } }
    }
    /// 添字で持つと、開いている間に state が変わって候補が前後したとき別の候補を指してしまう。nil は先頭
    var selectedTarget: PaletteTarget?
    let scope: PaletteScope

    init(scope: PaletteScope = .all) {
        self.scope = scope
    }

    /// session.state から候補を作り、query が空なら Recent を先頭に、空でなければ絞った節に分ける
    func sections(in session: Session) -> [PaletteSection] {
        CommandPalette.sections(
            CommandPalette.items(
                state: session.state, home: NSHomeDirectory(), scope: scope, spaceName: session.name(of:)),
            query: query, recent: session.recentTargets.targets)
    }

    /// 節を平らにした順。移動と確定はこの添字で行う
    func items(in session: Session) -> [PaletteItem] {
        sections(in: session).flatMap(\.items)
    }

    /// 選んでいる候補の添字。まだ選んでいない、または消えた候補なら開いた直後の既定(Recent の一つ前、無ければ先頭)
    func selectedIndex(in session: Session) -> Int {
        let sections = sections(in: session)
        let candidates = sections.flatMap(\.items)
        if let selectedTarget, let index = candidates.firstIndex(where: { $0.target == selectedTarget }) {
            return index
        }
        return CommandPalette.defaultIndex(sections, current: RecentTargets.current(of: session.state))
    }

    /// 候補が無ければ nil
    func selected(in session: Session) -> PaletteItem? {
        let candidates = items(in: session)
        guard !candidates.isEmpty else { return nil }
        return candidates[selectedIndex(in: session)]
    }

    func move(by delta: Int, in session: Session) {
        let candidates = items(in: session)
        guard !candidates.isEmpty else { return }
        let index = CommandPalette.step(selectedIndex(in: session), by: delta, count: candidates.count)
        selectedTarget = candidates[index].target
    }
}
