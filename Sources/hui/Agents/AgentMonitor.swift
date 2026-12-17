import AppKit
import HuiCore
import HuiServer

@MainActor
final class AgentMonitor {
    private let session: Session
    var sound: SoundPlayer?
    var sidepulse: SidePulseController? { didSet { syncSidePulse() } }
    private let notifier: (any AgentNotifying)?
    private let isAppActive: @MainActor () -> Bool
    private var trackers: [PaneID: AgentTracker] = [:]
    private let doneGrace: Duration
    private var settleTasks: [PaneID: Task<Void, Never>] = [:]
    /// 見張りのコマンドが終わって Done の行を出しているペイン。program status は終わると消えるので、evaluate が行ごと消さないよう覚える
    private var finishedPanes: Set<PaneID> = []
    private var lastFocusedPane: PaneID?
    private var activationObserver: NSObjectProtocol?

    init(
        session: Session, sound: SoundPlayer?, notifier: (any AgentNotifying)? = nil,
        sidepulse: SidePulseController? = nil,
        isAppActive: @escaping @MainActor () -> Bool = { NSApp.isActive },
        doneGrace: Duration = .seconds(1)
    ) {
        self.doneGrace = doneGrace
        self.session = session
        self.sound = sound
        self.notifier = notifier
        self.sidepulse = sidepulse
        self.isAppActive = isAppActive
        lastFocusedPane = session.state.activeTab.focusedPaneID
        session.onProgramStatusChanged = { [weak self] pane in
            self?.evaluate(pane)
        }
        session.onPanesChanged = { [weak self] in
            self?.panesChanged()
        }
        // hui が背面のまま終わった agent は、戻ってきてフォーカスペインを見た時点で既読になる
        activationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.appDidBecomeActive()
            }
        }
        // 起動時の list の返事は購読より先に Session に入っていることがあり、その記録には通知が来ないので一巡して拾う
        for paneID in session.state.panes.keys {
            evaluate(paneID)
        }
        // init の中の代入は didSet を呼ばない
        syncSidePulse()
    }

    isolated deinit {
        for task in settleTasks.values {
            task.cancel()
        }
        if let activationObserver {
            NotificationCenter.default.removeObserver(activationObserver)
        }
    }

    private func syncSidePulse() {
        sidepulse?.sync(session.state.agentRollup)
    }

    func handleNotify(_ event: NotifyEvent) {
        guard let failed = event.failed, let uuid = event.pane else { return }
        let paneID = PaneID(uuid: uuid)
        guard session.state.panes[paneID] != nil else { return }
        commandDidFinish(paneID, title: event.title, failed: failed)
    }

    func commandDidFinish(_ paneID: PaneID, title: String, failed: Bool) {
        defer { syncSidePulse() }
        guard
            let row = FinishedCommand.doneRow(
                replacing: session.state.panes[paneID]?.agent, title: title, failed: failed, at: Date())
        else { return }
        // updateAgent は panesChanged に再入するので、先に印を付けておく
        forgetTracker(paneID)
        finishedPanes.insert(paneID)
        session.updateAgent(paneID, row)
    }

    private func evaluate(_ paneID: PaneID) {
        defer { syncSidePulse() }
        let wasBlocked = trackers[paneID]?.state == .blocked
        guard let status = session.programStatus(of: paneID), let agentState = AgentState(programStatus: status.state)
        else {
            forgetTracker(paneID)
            if finishedPanes.contains(paneID) { return }
            session.updateAgent(paneID, nil)
            if wasBlocked {
                notifier?.remove(paneID)
            }
            return
        }
        finishedPanes.remove(paneID)
        let kind = AgentIdentity.kind(forApp: status.app) ?? .other
        var since = Date(timeIntervalSince1970: Double(status.since) / 1000)
        var tracker = trackers[paneID] ?? AgentTracker()
        let seen = isSeen(paneID)
        if seen {
            tracker.markSeen()
        }
        let wasSettling = tracker.isSettling
        let transition = tracker.apply(
            agentState, app: status.app, isError: status.state == "error", paneIsVisibleAndFocused: seen)
        trackers[paneID] = tracker
        if tracker.isSettling {
            // 完了と決まるまで一覧は working のまま動かさない
            scheduleSettle(paneID)
            return
        }
        cancelSettle(paneID)
        // 猶予の間に working へ戻ったのは同じ作業の続きなので、経過時間を数え直さない
        if wasSettling, tracker.state == .working, let known = session.state.panes[paneID]?.agent?.since {
            since = known
        }
        let info = AgentInfo(kind: kind, state: tracker.state, app: status.app, since: since)
        session.updateAgent(paneID, info)
        // 入力待ちを抜けたら request の通知は用済み。見ているペインで返答した場合はフォーカスが動かず、
        // 他に消す契機が無いのでここで消す(request は hui が前面でも出すため、ここを逃すと残り続ける)
        if wasBlocked, tracker.state != .blocked {
            notifier?.remove(paneID)
        }

        guard let transition else { return }
        announce(transition, for: paneID, agent: info, message: status.msg)
    }

    private func announce(_ transition: AgentTransition, for paneID: PaneID, agent: AgentInfo, message: String?) {
        switch transition {
        case .request: sound?.play(.blocked)
        case .done: sound?.play(.done)
        }
        // 見ている最中の完了や error は既読なので通知を出さない。出すと消す機会(フォーカスの移動)が来ず残り続ける
        if agent.state == .idle { return }
        post(transition, for: paneID, agent: agent, message: message)
    }

    private func scheduleSettle(_ paneID: PaneID) {
        guard settleTasks[paneID] == nil else { return }
        settleTasks[paneID] = Task { [weak self, doneGrace] in
            try? await Task.sleep(for: doneGrace)
            guard !Task.isCancelled else { return }
            self?.settle(paneID)
        }
    }

    private func cancelSettle(_ paneID: PaneID) {
        settleTasks.removeValue(forKey: paneID)?.cancel()
    }

    private func forgetTracker(_ paneID: PaneID) {
        trackers[paneID] = nil
        cancelSettle(paneID)
    }

    private func settle(_ paneID: PaneID) {
        settleTasks[paneID] = nil
        guard var tracker = trackers[paneID], let status = session.programStatus(of: paneID),
            let transition = tracker.settle(paneIsVisibleAndFocused: isSeen(paneID))
        else { return }
        defer { syncSidePulse() }
        trackers[paneID] = tracker
        let info = AgentInfo(
            kind: AgentIdentity.kind(forApp: status.app) ?? .other, state: tracker.state, app: status.app,
            since: Date(timeIntervalSince1970: Double(status.since) / 1000))
        session.updateAgent(paneID, info)
        announce(transition, for: paneID, agent: info, message: status.msg)
    }

    /// 「見ている」= hui が前面で、表示中のタブのフォーカスペイン。hui が背面ならフォーカスペインでも見ていない
    private func isSeen(_ paneID: PaneID) -> Bool {
        let state = session.state
        return isAppActive() && state.focusedPane.id == paneID && state.activeTab.tree.contains(paneID)
    }

    private func panesChanged() {
        let live = Set(session.state.panes.keys)
        trackers = trackers.filter { live.contains($0.key) }
        for closed in settleTasks.keys where !live.contains(closed) {
            cancelSettle(closed)
        }
        finishedPanes.formIntersection(live)
        notifier?.retainNotified(onlyPanes: live)

        let focused = session.state.activeTab.focusedPaneID
        guard focused != lastFocusedPane else {
            syncSidePulse()
            return
        }
        // updateAgent が changed() を通ってここへ再入するので、先に更新しておかないとフォーカスの変化を二重に扱う
        lastFocusedPane = focused
        markSeen(focused)
        syncSidePulse()
    }

    private func appDidBecomeActive() {
        markSeen(session.state.activeTab.focusedPaneID)
    }

    private func markSeen(_ paneID: PaneID) {
        if finishedPanes.remove(paneID) != nil {
            session.updateAgent(paneID, nil)
        }
        if var tracker = trackers[paneID], tracker.state == .done || tracker.state == .blocked {
            tracker.markSeen()
            trackers[paneID] = tracker
            if tracker.state == .idle, var info = session.state.panes[paneID]?.agent {
                info.state = .idle
                session.updateAgent(paneID, info)
            }
        }
        notifier?.didSee(paneID)
        syncSidePulse()
    }

    private func post(_ transition: AgentTransition, for paneID: PaneID, agent: AgentInfo, message: String?) {
        guard let notifier else { return }
        let state = session.state
        guard let pane = state.panes[paneID], let ws = state.workspace(containing: paneID),
            let tab = state.tab(containing: paneID)
        else { return }
        let notice = AgentNotice(
            agent: agent, transition: transition, workspace: session.name(of: ws),
            tab: state.displayName(of: tab, in: ws),
            session: TerminalTitle.sessionName(pane.title, kind: agent.kind), message: message)
        notifier.post(notice, for: paneID)
    }
}
