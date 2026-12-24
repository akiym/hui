import AppKit
import HuiCore
import HuiServer
import os

private let logger = Logger(category: "worker")

/// ワーカーを起こす頼みを 1 件ずつ人に尋ね、許されたものだけを起こす
@MainActor
final class WorkerApprovalController {
    private static let inset: CGFloat = 12

    private let session: Session
    private unowned let mainWindow: NSWindow
    weak var notifier: (any AgentNotifying)?
    private var queue: [SpawnRequest] = []
    private(set) var panel: WorkerApprovalPanel?

    var current: SpawnRequest? { queue.first }

    init(session: Session, mainWindow: NSWindow) {
        self.session = session
        self.mainWindow = mainWindow
    }

    /// 受け口を張ってから名乗る。名乗るまで huid は頼みを断る
    func start() {
        guard let client = session.attachment?.client else { return }
        // ServerClient のコールバックは main キューで呼ばれる
        client.onSpawn = { [weak self] request in
            MainActor.assumeIsolated { self?.receive(request) }
        }
        client.onSpawnWithdrawn = { [weak self] event in
            MainActor.assumeIsolated { self?.withdraw(event.id) }
        }
        Task {
            do {
                try await client.listenForSpawns()
            } catch {
                logger.error("cannot listen for workers: \(String(describing: error), privacy: .public)")
            }
        }
    }

    func receive(_ request: SpawnRequest) {
        // huid も見ているが、起こすのはこちらなので自分でも確かめる
        if let error = request.validationError() {
            answer(request, .failed(error))
            return
        }
        guard session.state.panes[PaneID(uuid: request.pane)] != nil else {
            answer(request, .failed("the requesting pane is not in this hui"))
            return
        }
        queue.append(request)
        if queue.count == 1 { showCurrent() }
        notify(request)
    }

    func withdraw(_ id: UUID) {
        guard let index = queue.firstIndex(where: { $0.id == id }) else { return }
        remove(at: index)
    }

    func relayout() {
        guard let panel else { return }
        let frame = mainWindow.frame
        let top = frame.minY + mainWindow.contentLayoutRect.maxY - Self.inset
        panel.setFrameOrigin(
            NSPoint(x: frame.maxX - Self.inset - panel.frame.width, y: top - panel.frame.height))
    }

    private func decide(_ id: UUID, approved: Bool) {
        guard let request = current, request.id == id else { return }
        remove(at: 0)
        answer(request, approved ? launch(request) : .denied)
    }

    private func launch(_ request: SpawnRequest) -> SpawnAnswer.Outcome {
        // 無いディレクトリだと PTY がホームで開き、尋ねたのと違う場所で動く
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: request.dir, isDirectory: &isDirectory), isDirectory.boolValue
        else { return .failed("no such directory: \(request.dir)") }
        let shell = ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh"
        guard
            let pane = session.openWorker(
                command: WorkerCommand.argv(for: request, shell: shell), cwd: request.dir,
                name: VisibleText.escaping(request.title, multiline: false), below: PaneID(uuid: request.pane))
        else { return .failed("hui could not open a space for the worker") }
        return .launched(pane.uuid)
    }

    private func answer(_ request: SpawnRequest, _ outcome: SpawnAnswer.Outcome) {
        guard let client = session.attachment?.client else { return }
        Task { try? await client.answerSpawn(SpawnAnswer(id: request.id, outcome: outcome)) }
    }

    private func remove(at index: Int) {
        let removed = queue.remove(at: index)
        notifier?.remove(PaneID(uuid: removed.pane))
        if index == 0 { showCurrent() }
    }

    private func showCurrent() {
        if let panel {
            mainWindow.removeChildWindow(panel)
            panel.close()
            self.panel = nil
        }
        guard let request = current else { return }
        let id = request.id
        let panel = WorkerApprovalPanel(prompt: prompt(for: request)) { [weak self] approved in
            self?.decide(id, approved: approved)
        }
        self.panel = panel
        relayout()
        // 子にすると、ウィンドウの移動と最小化に付いていく
        mainWindow.addChildWindow(panel, ordered: .above)
    }

    private func prompt(for request: SpawnRequest) -> WorkerPrompt {
        WorkerPrompt(
            requester: requesterName(request), directory: request.dir, agent: request.agent, title: request.title,
            worktree: request.worktree, newSandbox: request.newSandbox, prompt: request.prompt,
            home: NSHomeDirectory())
    }

    private func requesterName(_ request: SpawnRequest) -> String {
        session.state.workspace(containing: PaneID(uuid: request.pane)).map { session.name(of: $0) } ?? "A pane"
    }

    /// 見ていないときだけ知らせる。クリックすると頼んだペインに移る
    private func notify(_ request: SpawnRequest) {
        guard !NSApp.isActive || mainWindow.isMiniaturized else { return }
        let prompt = prompt(for: request)
        notifier?.post(
            AgentNotice(
                title: prompt.message, subtitle: nil, location: nil,
                message: prompt.rows.first?.value),
            for: PaneID(uuid: request.pane))
    }
}
