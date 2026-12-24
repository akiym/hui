import AppKit
import GhosttyKit
import HuiCore
import HuiServer
import os

private let logger = Logger(category: "app")

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var session: Session?
    private var windowController: MainWindowController?
    private var keyRouter: KeyRouter?
    private var agentMonitor: AgentMonitor?
    private var notifier: AgentNotifier?
    private let paths = ConfigPaths.current
    private var sigtermSource: DispatchSourceSignal?
    private var serverExitSource: DispatchSourceProcess?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // SIGTERM(dev.sh の killall、e2e の Process.terminate)でも通常の終了経路を通す。
        // e2e はウィンドウが見えた直後に送るので、ウィンドウを出す何よりも先に入れる。
        // この時点ではまだ session が無いが、終了経路は session == nil でも通れる
        signal(SIGTERM, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        source.setEventHandler {
            MainActor.assumeIsolated { NSApp.terminate(nil) }
        }
        source.resume()
        sigtermSource = source

        NSApp.mainMenu = makeMainMenu()

        let (config, configError) = ConfigPaths.load(file: paths.configFile)
        if let configError {
            logger.error("config error: \(configError.description, privacy: .public)")
            showAlert(
                message: "Could not load the configuration. Starting with the default settings.",
                info: configError.description)
        }

        let ghostty: GhosttyApp
        do {
            ghostty = try GhosttyApp(extraConfigFile: paths.ghosttyConfigFile)
        } catch {
            logger.critical("failed to initialize ghostty: \(String(describing: error), privacy: .public)")
            showAlert(message: "Could not initialize the terminal.", info: String(describing: error))
            NSApp.terminate(nil)
            return
        }

        Task { @MainActor [weak self] in
            await self?.finishLaunching(config: config, ghostty: ghostty)
        }
    }

    private func finishLaunching(config: Config, ghostty: GhosttyApp) async {
        let store = SessionStore(file: paths.stateFile)
        let loaded = store.load()
        let kept = loaded?.keeping(Self.isDirectory)
        if let loaded, let kept, kept.workspaces.count < loaded.workspaces.count {
            logger.info(
                "dropped \(loaded.workspaces.count - kept.workspaces.count) workspace(s) whose directory no longer exists"
            )
        }
        let state = kept.flatMap { SessionState(restoring: $0) } ?? SessionState(initialCwd: NSHomeDirectory())
        let attachment = await connectServer()
        let session = Session(
            config: config, configDirectory: paths.configDirectory, ghostty: ghostty, state: state,
            attachment: attachment,
            windowFrame: kept?.window)
        session.onSnapshotChanged = { store.save($0) }
        session.askCloseSpace = { [weak session] prompt in await CloseSpaceSheet.run(prompt, in: session?.window) }
        session.killOrphanedPanes()
        let keyRouter = KeyRouter(session: session)
        session.keyRouter = keyRouter
        self.keyRouter = keyRouter
        let windowController = MainWindowController(session: session)
        self.session = session
        self.windowController = windowController
        windowController.showWindow(nil)

        let sound = SoundPlayer(config: session.config.sound, configDirectory: session.configDirectory)
        let sidepulse = SidePulseController(config: session.config.sidepulse)
        let notifier = AgentNotifier(
            isolated: paths.isIsolated, onOpen: { [weak session] pane in session?.focus(pane) })
        let agentMonitor = AgentMonitor(session: session, sound: sound, notifier: notifier, sidepulse: sidepulse)
        self.agentMonitor = agentMonitor
        self.notifier = notifier
        // ServerClient のコールバックは main キューで呼ばれる
        session.attachment?.client.onNotify = { [weak self] event in
            MainActor.assumeIsolated {
                self?.handleNotify(event)
            }
        }

        windowController.workerApproval.notifier = notifier
        windowController.workerApproval.start()

        // AppDelegate が session を、session がこのクロージャを保持するので、どちらも強参照で捕まえない
        session.onConfigReloaded = { [weak self] in
            guard let session = self?.session else { return }
            self?.agentMonitor?.sound = SoundPlayer(
                config: session.config.sound, configDirectory: session.configDirectory)
            let wanted = session.config.sidepulse
            if let current = self?.agentMonitor?.sidepulse, current.config == wanted {
                current.rediscover()
            } else {
                self?.agentMonitor?.sidepulse?.shutdown()
                self?.agentMonitor?.sidepulse = SidePulseController(config: wanted)
            }
        }
        session.onConfigReloadFailed = { [weak self] error in
            self?.showAlert(
                message: "Could not reload the configuration. The current settings are kept.", info: error.description)
        }
    }

    private func handleNotify(_ event: NotifyEvent) {
        guard let session else { return }
        let state = session.state
        var target: (pane: PaneID, location: String)?
        if let uuid = event.pane {
            let paneID = PaneID(uuid: uuid)
            if state.panes[paneID] != nil, let ws = state.workspace(containing: paneID),
                let tab = state.tab(containing: paneID)
            {
                target = (paneID, "\(session.name(of: ws)) · \(state.displayName(of: tab, in: ws))")
            }
        }
        let notice = AgentNotice(
            title: event.title, subtitle: event.subtitle, location: target?.location, message: event.body)
        if let target {
            notifier?.post(notice, for: target.pane)
        } else {
            notifier?.post(notice, identifier: event.id.uuidString)
        }
        agentMonitor?.handleNotify(event)
        if event.sound {
            agentMonitor?.sound?.play(.done)
        }
    }

    private func connectServer() async -> SurfaceAttachment? {
        guard let executable = Bundle.main.executableURL else {
            showAlert(
                message: "Could not start the session server. Panes will not survive a restart.",
                info: "cannot locate the hui executable")
            return nil
        }
        let huid = HelperBundle.huid(forAppExecutable: executable)
        let clientName = "hui \(Hui.version)"
        do {
            let client: ServerClient
            do {
                client = try await DaemonLauncher.connectOrSpawn(
                    executable: huid, paths: paths.server, client: clientName)
            } catch ServerClientError.protocolMismatch(let serverProtocol) {
                logger.info("huid speaks protocol \(serverProtocol, privacy: .public)")
                guard paths.isIsolated || askToRestartServer() else { return nil }
                await ServerClient.shutdownIfRunning(socketPath: paths.server.socket.path)
                client = try await DaemonLauncher.connectOrSpawn(
                    executable: huid, paths: paths.server, client: clientName)
            }
            reapWhenExited(client.serverPID)
            return SurfaceAttachment(
                client: client, socket: paths.server.socket,
                attachExecutable: SurfaceAttachment.attachExecutable(besides: executable))
        } catch {
            logger.error("cannot connect to huid: \(String(describing: error), privacy: .public)")
            showAlert(
                message: "Could not start the session server. Panes will not survive a restart.",
                info: String(describing: error))
            return nil
        }
    }

    private func askToRestartServer() -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "The session server is from another version of hui."
        alert.informativeText =
            "Restart Server ends the sessions it holds. Continue Without Persistence keeps them running, but this hui will not reconnect to them."
        alert.addButton(withTitle: "Restart Server")
        alert.addButton(withTitle: "Continue Without Persistence")
        return alert.runModal() == .alertFirstButtonReturn
    }

    /// launchd 経由で起こした huid は自分の子ではないので waitpid は ECHILD を返すだけだが、
    /// DispatchSource の exit 監視はどの pid にも効く。launchd が使えず直接起こしたときだけ子になり、
    /// 落ちたときに zombie として残さないよう waitpid で回収する
    private func reapWhenExited(_ pid: pid_t) {
        let source = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: .main)
        source.setEventHandler { [weak self] in
            waitpid(pid, nil, WNOHANG)
            MainActor.assumeIsolated {
                self?.serverExitSource?.cancel()
                self?.serverExitSource = nil
            }
        }
        source.resume()
        serverExitSource = source
        // 監視を始める前に終わっていた場合は exit の通知が来ないことがあるので、ここでも一度回収を試みる
        waitpid(pid, nil, WNOHANG)
    }

    @objc private func reloadConfiguration(_ sender: Any?) {
        session?.reloadConfig()
    }

    @objc private func quitAndKillSessions(_ sender: Any?) {
        guard let session, session.attachment != nil else {
            NSApp.terminate(nil)
            return
        }
        if !paths.isIsolated {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "Quit hui and end all sessions?"
            alert.addButton(withTitle: "Quit and Kill")
            alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        // huid がペインを殺すと終了通知でペインが閉じていき、保存した構成が崩れる。構成は残したいので先に書いて保存を止める
        session.flushSnapshot()
        session.onSnapshotChanged = nil
        session.attachment?.client.onPaneExited = nil
        // terminate は戻らずにプロセスを終えるので、先に済んだ方だけが効く。huid が応えなくても 2 秒で終える
        Task { @MainActor in
            await session.shutdownServer()
            NSApp.terminate(nil)
        }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(2))
            NSApp.terminate(nil)
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    func applicationWillTerminate(_ notification: Notification) {
        agentMonitor?.sidepulse?.shutdown()
        session?.flushSnapshot()
        session?.attachment?.client.close()
    }

    private func showAlert(message: String, info: String) {
        // 隔離中(e2e)にモーダルが main スレッドを止めると、終了の指示に応えられなくなる
        if paths.isIsolated {
            FileHandle.standardError.write(Data((ConfigPaths.alertLine(title: message, message: info) + "\n").utf8))
            return
        }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = message
        alert.informativeText = info
        alert.addButton(withTitle: "OK")
        _ = alert.runModal()
    }

    private static func isDirectory(_ path: String) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) && isDirectory.boolValue
    }

    static func makeEditMenu() -> NSMenu {
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(NSMenuItem(title: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c"))
        editMenu.addItem(NSMenuItem(title: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v"))
        editMenu.addItem(NSMenuItem(title: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a"))
        editMenu.addItem(.separator())
        // 検索欄にフォーカスがあると libghostty の binding を通らないので、Ghostty の既定キーをここで受ける
        let findItems: [(String, Selector, String, NSEvent.ModifierFlags)] = [
            ("Find\u{2026}", #selector(SurfaceView.find(_:)), "f", [.command]),
            ("Find Next", #selector(SurfaceView.findNext(_:)), "g", [.command]),
            ("Find Previous", #selector(SurfaceView.findPrevious(_:)), "g", [.command, .shift]),
            // ⌘E は command_palette の既定キーなので譲る。メニューの key equivalent は keyDown より先に取るため
            ("Use Selection for Find", #selector(SurfaceView.selectionForFind(_:)), "", []),
            ("Hide Find Bar", #selector(SurfaceView.findHide(_:)), "f", [.command, .shift]),
        ]
        for (title, action, key, mask) in findItems {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
            item.keyEquivalentModifierMask = mask
            editMenu.addItem(item)
        }
        return editMenu
    }

    @objc func showAbout(_ sender: Any?) {
        NSApp.orderFrontStandardAboutPanel(options: Self.aboutPanelOptions)
    }

    static var aboutPanelOptions: [NSApplication.AboutPanelOptionKey: Any] {
        let info = ghostty_info()
        let ghosttyVersion = String(
            decoding: UnsafeRawBufferPointer(start: info.version, count: Int(info.version_len)), as: UTF8.self)
        return [
            .applicationName: "hui",
            // bundle の無い起動(swift run、テスト)でも版が出るよう Info.plist ではなく Hui.version を渡す
            .applicationVersion: Hui.version,
            // 空にしないと CFBundleVersion が "(1.2.3)" のように同じ値で重ねて出る
            .version: "",
            .credits: NSAttributedString(
                string: "libghostty \(ghosttyVersion)",
                attributes: [.font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize)]),
        ]
    }

    func makeMainMenu() -> NSMenu {
        let mainMenu = NSMenu()

        let appMenu = NSMenu(title: "hui")
        let aboutItem = NSMenuItem(title: "About hui", action: #selector(showAbout(_:)), keyEquivalent: "")
        aboutItem.target = self
        appMenu.addItem(aboutItem)
        appMenu.addItem(.separator())
        let reloadItem = NSMenuItem(
            title: "Reload Configuration", action: #selector(reloadConfiguration(_:)), keyEquivalent: ",")
        reloadItem.keyEquivalentModifierMask = [.command, .shift]
        reloadItem.target = self
        appMenu.addItem(reloadItem)
        appMenu.addItem(.separator())
        let quitAndKillItem = NSMenuItem(
            title: "Quit and Kill Sessions", action: #selector(quitAndKillSessions(_:)), keyEquivalent: "q")
        quitAndKillItem.keyEquivalentModifierMask = [.command, .option]
        quitAndKillItem.target = self
        appMenu.addItem(quitAndKillItem)
        appMenu.addItem(
            NSMenuItem(title: "Quit hui", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        let appItem = NSMenuItem()
        appItem.submenu = appMenu
        mainMenu.addItem(appItem)

        let editItem = NSMenuItem()
        editItem.submenu = Self.makeEditMenu()
        mainMenu.addItem(editItem)

        let windowMenu = NSMenu(title: "Window")
        // cmd+w は Ghostty の close_surface(ペインを閉じる)に渡したいので、ウィンドウを閉じるのは cmd+shift+w にする
        windowMenu.addItem(
            NSMenuItem(title: "Close Window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "W"))
        let windowItem = NSMenuItem()
        windowItem.submenu = windowMenu
        mainMenu.addItem(windowItem)
        NSApp.windowsMenu = windowMenu

        return mainMenu
    }
}
