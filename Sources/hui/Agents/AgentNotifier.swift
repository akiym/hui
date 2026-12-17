import AppKit
import HuiCore
import UserNotifications
import os

private let logger = Logger(category: "notification")

/// AgentMonitor が通知センターに触る口。テストでは記録だけする偽物に差し替える
@MainActor
protocol AgentNotifying: AnyObject {
    func post(_ notice: AgentNotice, for pane: PaneID)
    func remove(_ pane: PaneID)
    func didSee(_ pane: PaneID)
    func retainNotified(onlyPanes live: Set<PaneID>)
}

@MainActor
final class AgentNotifier: NSObject, AgentNotifying, UNUserNotificationCenterDelegate {
    private enum Authorization {
        case notRequested
        case requesting
        case requested
    }

    private let center: UNUserNotificationCenter
    private let onOpen: (PaneID) -> Void
    private var authorization: Authorization = .notRequested
    private var pending: [(notice: AgentNotice, identifier: String, pane: PaneID?)] = []
    private var notifiedPanes: Set<PaneID> = []

    init?(isolated: Bool, onOpen: @escaping (PaneID) -> Void) {
        // bundle の無いプロセス(swift run やテスト)では UNUserNotificationCenter.current() が例外を投げる
        guard !isolated, Bundle.main.bundleIdentifier != nil else { return nil }
        center = UNUserNotificationCenter.current()
        self.onOpen = onOpen
        super.init()
        center.delegate = self
    }

    func post(_ notice: AgentNotice, for pane: PaneID) {
        notifiedPanes.insert(pane)
        enqueue(notice, identifier: pane.uuid.uuidString, pane: pane)
    }

    func post(_ notice: AgentNotice, identifier: String) {
        enqueue(notice, identifier: identifier, pane: nil)
    }

    func remove(_ pane: PaneID) {
        notifiedPanes.remove(pane)
        pending.removeAll { $0.pane == pane }
        center.removeDeliveredNotifications(withIdentifiers: [pane.uuid.uuidString])
    }

    /// ペインを見た(フォーカスが移ってきた、または hui が前面に戻った)ので、そのペインの通知を消す
    func didSee(_ pane: PaneID) {
        if notifiedPanes.contains(pane) {
            remove(pane)
        }
    }

    func retainNotified(onlyPanes live: Set<PaneID>) {
        for closed in notifiedPanes.subtracting(live) {
            remove(closed)
        }
    }

    private func enqueue(_ notice: AgentNotice, identifier: String, pane: PaneID?) {
        switch authorization {
        case .requested:
            postIfAuthorized(notice, identifier: identifier, pane: pane)
        case .requesting:
            pending.append((notice, identifier, pane))
        case .notRequested:
            authorization = .requesting
            pending.append((notice, identifier, pane))
            center.requestAuthorization(options: [.alert]) { @Sendable [weak self] granted, error in
                Task { @MainActor in
                    self?.finishAuthorization(granted: granted, error: error)
                }
            }
        }
    }

    private func finishAuthorization(granted: Bool, error: Error?) {
        authorization = .requested
        if !granted {
            let reason = error.map { String(describing: $0) } ?? "denied"
            logger.info("notifications are not authorized: \(reason, privacy: .public)")
        }
        let queued = pending
        pending = []
        for item in queued {
            postIfAuthorized(item.notice, identifier: item.identifier, pane: item.pane)
        }
    }

    // 許可はシステム設定でいつでも変わるので、出すたびに今の状態を見る
    private func postIfAuthorized(_ notice: AgentNotice, identifier: String, pane: PaneID?) {
        center.getNotificationSettings { @Sendable [weak self] settings in
            let status = settings.authorizationStatus
            Task { @MainActor in
                switch status {
                case .authorized, .provisional:
                    self?.add(notice, identifier: identifier, pane: pane)
                default:
                    logger.info("notifications are not authorized: status \(status.rawValue)")
                }
            }
        }
    }

    private func add(_ notice: AgentNotice, identifier: String, pane: PaneID?) {
        let content = UNMutableNotificationContent()
        content.title = notice.title
        content.subtitle = notice.subtitle ?? ""
        content.body = notice.body
        if let pane {
            content.userInfo = ["pane": pane.uuid.uuidString]
        }
        let request = UNNotificationRequest(identifier: identifier, content: content, trigger: nil)
        center.add(request) { @Sendable error in
            if let error {
                logger.error("failed to post notification: \(String(describing: error), privacy: .public)")
            }
        }
    }

    private func open(_ id: String?) {
        NSApp.activate()
        guard let id, let uuid = UUID(uuidString: id) else { return }
        onOpen(PaneID(uuid: uuid))
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .list])
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let id = response.notification.request.content.userInfo["pane"] as? String
        Task { @MainActor [weak self] in
            self?.open(id)
        }
        completionHandler()
    }
}
