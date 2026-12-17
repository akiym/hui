import AppKit
import GhosttyKit
import HuiCore
import HuiServer
import Testing

@testable import hui

struct WaitTimeout: Error, CustomStringConvertible {
    let description: String
}

@MainActor final class AppHarness {
    // ghostty_init はプロセスで一度しか呼べないので、テストをまたいで 1 つの GhosttyApp を使い回す
    private static var shared: GhosttyApp?

    let session: Session
    let keyRouter: KeyRouter
    let windowController: MainWindowController
    let server: ServerClient
    let serverPaths: ServerPaths
    private let configDirectory: URL
    private var agentMonitor: AgentMonitor?
    /// テストプロセスは前面に出ないので、AgentMonitor には NSApp.isActive の代わりにこれを見せる
    var appActive = true
    private var foregroundPIDs: [PaneID: pid_t] = [:]

    private init(
        session: Session, keyRouter: KeyRouter, windowController: MainWindowController, server: ServerClient,
        serverPaths: ServerPaths, configDirectory: URL
    ) {
        self.session = session
        self.keyRouter = keyRouter
        self.windowController = windowController
        self.server = server
        self.serverPaths = serverPaths
        self.configDirectory = configDirectory
    }

    /// serverPaths を渡すと、前のハーネスが残した huid に繋ぎ直す
    /// shell を省くと、ユーザーの shell 設定やプロンプトに左右されないよう素の対話 bash を起動する
    static func make(
        state: SessionState? = nil, serverPaths: ServerPaths? = nil, windowFrame: String? = nil,
        shell: ShellConfig = ShellConfig(command: ["/bin/bash", "--noprofile", "--norc"], integration: .none)
    ) async throws -> AppHarness {
        let ghostty = try sharedGhostty()
        let tmp = try shortTemporaryDirectory()
        let paths = serverPaths ?? ServerPaths(directory: tmp.appendingPathComponent("state", isDirectory: true))
        let server = try await DaemonLauncher.connectOrSpawn(
            executable: try builtExecutable(named: "huid"), paths: paths, client: "test")
        let attachment = SurfaceAttachment(
            client: server, socket: paths.socket, attachExecutable: try builtExecutable(named: "hui-attach"))
        var config = Config.default
        config.shell = shell
        let session = Session(
            config: config, configDirectory: tmp, ghostty: ghostty,
            state: state ?? SessionState(initialCwd: NSHomeDirectory()), attachment: attachment,
            windowFrame: windowFrame)
        let router = KeyRouter(session: session)
        session.keyRouter = router
        let windowController = MainWindowController(session: session)
        windowController.showWindow(nil)
        session.setWindowFocused(true)
        let harness = AppHarness(
            session: session, keyRouter: router, windowController: windowController, server: server,
            serverPaths: paths, configDirectory: tmp)
        try await Task.sleep(for: .milliseconds(100))
        return harness
    }

    private static func sharedGhostty() throws -> GhosttyApp {
        if let shared { return shared }
        if getenv("GHOSTTY_RESOURCES_DIR") == nil {
            let packageRoot = URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .deletingLastPathComponent()
            let resources = packageRoot.appendingPathComponent("vendor/ghostty-resources/ghostty").path
            if FileManager.default.fileExists(atPath: resources) {
                setenv("GHOSTTY_RESOURCES_DIR", resources, 1)
            }
        }
        let configFile = try GhosttyTestConfig.write(into: try shortTemporaryDirectory())
        let app = try GhosttyApp(extraConfigFile: configFile)
        shared = app
        return app
    }

    var paneArea: PaneAreaView {
        Self.firstSubview(of: PaneAreaView.self, in: windowController.window!.contentView!)!
    }

    var focusedView: SurfaceView {
        session.surfaceView(for: session.state.activeTab.focusedPaneID)!
    }

    func surfaceViews(in view: NSView) -> [SurfaceView] {
        view.subviews.flatMap { sub -> [SurfaceView] in
            if let surface = sub as? SurfaceView { return surface.isHidden ? [] : [surface] }
            return surfaceViews(in: sub)
        }
    }

    private static func firstSubview<T: NSView>(of type: T.Type, in view: NSView) -> T? {
        for sub in view.subviews {
            if let match = sub as? T { return match }
            if let match = firstSubview(of: type, in: sub) { return match }
        }
        return nil
    }

    func sendText(_ text: String) {
        guard let surface = focusedView.surface else {
            Issue.record("focused pane has no surface")
            return
        }
        text.withCString { ghostty_surface_text(surface, $0, UInt(text.utf8.count)) }
    }

    func press(_ event: NSEvent) -> Bool {
        keyRouter.handle(event, from: focusedView)
    }

    func startAgentMonitor(notifier: (any AgentNotifying)? = nil) {
        agentMonitor = AgentMonitor(
            session: session, sound: nil, notifier: notifier, isAppActive: { [unowned self] in self.appActive },
            doneGrace: .milliseconds(50))
        // 本番は AppDelegate が張る。コールバックは main で呼ばれる
        server.onNotify = { [weak self] event in
            MainActor.assumeIsolated {
                self?.agentMonitor?.handleNotify(event)
            }
        }
    }

    func foregroundPID(of pane: PaneID) -> pid_t? {
        foregroundPIDs[pane]
    }

    // RunLoop を入れ子で回すと、swift-testing が MainActor のテストを走らせている main queue のブロックに戻れず、
    // libghostty の wakeup(DispatchQueue.main.async)が溜まったままになる。Task.sleep で main actor を明け渡して待つ
    func waitUntil(seconds: Double = 10, _ description: String, _ condition: () throws -> Bool) async throws {
        try await waitUntilAsync(seconds: seconds, description) { try condition() }
    }

    func waitUntilAsync(seconds: Double = 10, _ description: String, _ condition: () async throws -> Bool) async throws
    {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            // hui は前面 pid を持たないので、テストが待つ間にここで huid に聞き直す
            for pane in session.state.panes.keys {
                let pid = try? await server.foregroundPID(of: pane.uuid)
                foregroundPIDs[pane] = pid == 0 ? nil : pid
            }
            if try await condition() { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        if try await condition() { return }
        let screen = session.surfaceView(for: session.state.activeTab.focusedPaneID)?.readScreenText() ?? ""
        throw WaitTimeout(description: "timed out waiting for \(description)\n--- screen ---\n\(screen)")
    }

    func tearDown(keepServer: Bool = false) {
        // 開いたままの子 panel を後続のテストに残さない
        windowController.commandPalette.close(reason: .resignedKey)
        session.onStateChanged = nil
        for id in session.state.panes.keys {
            session.surfaceView(for: id)?.close()
        }
        // performClose は windowShouldClose を通って NSApp.terminate になるので、close で直接閉じる
        windowController.window?.close()
        agentMonitor = nil
        server.onPaneExited = nil
        server.close()
        if !keepServer {
            // tearDown は defer から同期的に呼ばれるので、huid が止まるまでここで待つ
            let socketPath = serverPaths.socket.path
            let done = DispatchSemaphore(value: 0)
            Task.detached {
                await ServerClient.shutdownIfRunning(socketPath: socketPath)
                done.signal()
            }
            done.wait()
            try? FileManager.default.removeItem(at: serverPaths.directory)
        }
        // 既定では huid の socket もこの下にあるので、残す huid に後から繋げるよう消さずにおく
        if !keepServer {
            try? FileManager.default.removeItem(at: configDirectory)
        }
    }
}

/// 通知センターの代わりに、出した・消したペインを記録する
@MainActor final class NotifierSpy: AgentNotifying {
    private(set) var posted: [(notice: AgentNotice, pane: PaneID)] = []
    private(set) var removed: [PaneID] = []
    private var notifiedPanes: Set<PaneID> = []

    func post(_ notice: AgentNotice, for pane: PaneID) {
        notifiedPanes.insert(pane)
        posted.append((notice, pane))
    }

    func remove(_ pane: PaneID) {
        notifiedPanes.remove(pane)
        removed.append(pane)
    }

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
}
