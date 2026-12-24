import Foundation
import HuiCore
import HuiServer
import os

private let logger = Logger(category: "session")

/// huid から届いたペインごとの記録。ペインを閉じたら `forget` でまとめて消す
struct HuidPaneRecords {
    /// huid が通知で知らせてくる項目
    enum Field {
        case status
        case process
        case watch
    }

    private struct Record {
        var status: ProgramStatus?
        var notified: Set<Field> = []
    }

    private var records: [PaneID: Record] = [:]

    func status(of pane: PaneID) -> ProgramStatus? {
        records[pane]?.status
    }

    /// 変わったら true
    mutating func setStatus(_ status: ProgramStatus?, for pane: PaneID) -> Bool {
        guard records[pane]?.status != status else { return false }
        records[pane, default: Record()].status = status
        return true
    }

    /// 起動時の list の返事は main に届くのが遅れ、その後に huid が流した通知の方が先に届くことがある。
    /// 通知は list の内容より新しい(記録が消えた通知も)ので、通知を受けた項目は list で触らない
    mutating func noteNotified(_ field: Field, for pane: PaneID) {
        records[pane, default: Record()].notified.insert(field)
    }

    func isNotified(_ field: Field, for pane: PaneID) -> Bool {
        records[pane]?.notified.contains(field) ?? false
    }

    mutating func forget(_ pane: PaneID) {
        records[pane] = nil
    }
}

extension Session {
    func subscribeToHuid() {
        guard let client = attachment?.client else { return }
        client.onPaneExited = onMain { $0.handlePaneExited($1) }
        client.onPaneStatus = onMain { $0.handlePaneStatus($1) }
        client.onPaneProcess = onMain { $0.handlePaneProcess($1) }
        client.onPaneWatch = onMain { $0.handlePaneWatch($1) }
    }

    /// ServerClient のコールバックは main キューで呼ばれる
    private func onMain<Event: Sendable>(
        _ handler: @escaping @MainActor @Sendable (Session, Event) -> Void
    ) -> @Sendable (Event) -> Void {
        { [weak self] event in
            MainActor.assumeIsolated {
                guard let self else { return }
                handler(self, event)
            }
        }
    }

    func programStatus(of pane: PaneID) -> ProgramStatus? {
        huidPanes.status(of: pane)
    }

    /// 起動直後に異常終了したシェルは閉じずに残し、libghostty の "Process exited" で出力を見せる。
    /// 閉じると開き直しを繰り返すことになるので
    nonisolated static func shouldClose(onExit status: ExitStatus, runtimeMilliseconds: UInt64) -> Bool {
        status == .exited(0) || runtimeMilliseconds > 250
    }

    func handlePaneExited(_ event: PaneExitedEvent) {
        let pane = PaneID(uuid: event.pane)
        guard state.panes[pane] != nil else { return }
        if isWorker(pane) {
            // sbxwrap のエラーや agent の最後の出力を読めるよう残す。もう動いていないので、状態の記録だけ片付ける
            setProgramStatus(nil, for: pane)
            updatePane(pane) { $0.processName = nil }
            return
        }
        if Self.shouldClose(onExit: event.status, runtimeMilliseconds: event.runtimeMilliseconds) {
            closePane(pane)
        }
    }

    func handlePaneStatus(_ event: PaneStatusEvent) {
        let pane = PaneID(uuid: event.pane)
        guard state.panes[pane] != nil else { return }
        huidPanes.noteNotified(.status, for: pane)
        setProgramStatus(event.status, for: pane)
    }

    func handlePaneProcess(_ event: PaneProcessEvent) {
        let pane = PaneID(uuid: event.pane)
        guard state.panes[pane] != nil else { return }
        huidPanes.noteNotified(.process, for: pane)
        updatePane(pane) { $0.processName = event.process }
    }

    func handlePaneWatch(_ event: PaneWatchEvent) {
        let pane = PaneID(uuid: event.pane)
        guard state.panes[pane] != nil else { return }
        if let refusal = event.refusal {
            beep()
            logger.info(
                "notify_when_done refused for \(event.pane.uuidString, privacy: .public): \(refusal, privacy: .public)")
        }
        huidPanes.noteNotified(.watch, for: pane)
        updatePane(pane) { $0.watching = event.watching }
    }

    private func setProgramStatus(_ status: ProgramStatus?, for pane: PaneID) {
        guard huidPanes.setStatus(status, for: pane) else { return }
        onProgramStatusChanged?(pane)
    }

    /// 復元で落ちたワークスペースやタブのペインは huid に残ったまま誰も繋がず、huid も終われなくなるので終わらせる。
    /// 一覧が返った時点の構成と比べるので、その間に開いたペインは残る。残すペインの 7501 の記録と前景プロセス名、
    /// 終わったら通知する指定もこの一覧で埋める
    func killOrphanedPanes() {
        guard let client = attachment?.client else { return }
        Task { @MainActor [weak self] in
            guard let panes = try? await client.list() else { return }
            self?.restoreProgramStatuses(from: panes)
            self?.restorePaneAttributes(from: panes)
            for info in panes {
                guard let self, self.state.panes[PaneID(uuid: info.pane)] == nil else { continue }
                logger.info("killing orphaned pane \(info.pane.uuidString, privacy: .public)")
                try? await client.kill(info.pane)
            }
        }
    }

    private func restoreProgramStatuses(from panes: [PaneInfo]) {
        for info in panes {
            let pane = PaneID(uuid: info.pane)
            guard let status = info.status, state.panes[pane] != nil, !huidPanes.isNotified(.status, for: pane) else {
                continue
            }
            setProgramStatus(status, for: pane)
        }
    }

    private func restorePaneAttributes(from panes: [PaneInfo]) {
        for info in panes {
            let pane = PaneID(uuid: info.pane)
            guard let current = state.panes[pane] else { continue }
            let watching = info.watching ?? false
            let setsProcess = !huidPanes.isNotified(.process, for: pane) && current.processName != info.process
            let setsWatching = !huidPanes.isNotified(.watch, for: pane) && current.watching != watching
            guard setsProcess || setsWatching else { continue }
            updatePane(pane) {
                if setsProcess { $0.processName = info.process }
                if setsWatching { $0.watching = watching }
            }
        }
    }

    func shutdownServer() async {
        guard let client = attachment?.client else { return }
        do {
            try await client.shutdown()
        } catch {
            logger.error("huid shutdown failed: \(String(describing: error), privacy: .public)")
        }
    }

    /// 手元の watching は変えず、huid の paneWatch を待って変える。断られたときに表示が一瞬だけ付くのを避けるため
    func notifyWhenDone() {
        guard let client = attachment?.client else {
            beep()
            return
        }
        let pane = state.activeTab.focusedPaneID
        let on = !(state.panes[pane]?.watching ?? false)
        Task { [weak self] in
            do {
                try await client.watch(pane.uuid, on)
            } catch {
                self?.beep()
            }
        }
    }
}
