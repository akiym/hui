import AppKit
import GhosttyKit
import HuiCore
import HuiServer
import Testing

@testable import hui

/// armNotifyWhenDone に渡して鳴った回数を呼び出し側と共有するので、参照型にする
@MainActor private final class BeepCounter {
    private(set) var count = 0

    func install(on session: Session) {
        session.beep = { [self] in count += 1 }
    }
}

@MainActor
@Suite(.serialized, .timeLimit(.minutes(2))) struct SessionIntegrationTests {
    @Test func shellStartsInTheFirstPane() async throws {
        let app = try await AppHarness.make()
        defer { app.tearDown() }
        let pane = app.session.state.activeTab.focusedPaneID
        try await app.waitUntil("shell") { app.foregroundPID(of: pane) != nil }
        try await app.waitUntil("prompt") { !(app.focusedView.readScreenText() ?? "").isEmpty }
    }

    @Test func panesReattachToTheSameShellWhenSessionIsRecreated() async throws {
        let first = try await AppHarness.make()
        let pane = first.session.state.activeTab.focusedPaneID
        try await first.waitUntil("shell pid") { first.foregroundPID(of: pane) != nil }
        let pid = try #require(first.foregroundPID(of: pane))
        first.sendText("HUI_MARK=1; printf 'mark-%s\\n' set\n")
        // surface を閉じると hui-attach も終わるので、打った行がシェルに届いてから閉じる
        try await first.waitUntil("mark set") { (first.focusedView.readScreenText() ?? "").contains("mark-set") }
        let state = first.session.state
        let paths = first.serverPaths
        first.tearDown(keepServer: true)
        let second = try await AppHarness.make(state: state, serverPaths: paths)
        defer { second.tearDown() }
        try await second.waitUntil("same shell") { second.foregroundPID(of: pane) == pid }
        try await second.waitUntil("mark replayed") { (second.focusedView.readScreenText() ?? "").contains("mark-set") }
        second.sendText("echo mark=$HUI_MARK\n")
        try await second.waitUntil("variable survived") {
            (second.focusedView.readScreenText() ?? "").contains("mark=1")
        }
    }

    @Test func replayReflowsToTheCurrentGrid() async throws {
        let first = try await AppHarness.make()
        let window = try #require(first.windowController.window)
        let visible = try #require(window.screen ?? NSScreen.main).visibleFrame
        window.setFrame(
            NSRect(x: visible.minX.rounded(.down), y: visible.minY.rounded(.down), width: 640, height: 480),
            display: true)
        let pane = first.session.state.activeTab.focusedPaneID
        try await first.waitUntil("shell") { first.foregroundPID(of: pane) != nil }
        // ghostty_surface_size の引数は IUO なので、#require を引数に直接書くと非 optional の overload に解決されて冗長の警告が出る
        let narrowSurface = try #require(first.focusedView.surface)
        let narrow = Int(ghostty_surface_size(narrowSurface).columns)
        try #require(narrow >= 30)
        // ウィンドウの縮小は libghostty の IO スレッドが後から端末に適用するので、シェルが新しい幅を見るまで待つ。
        // 目印は打ち込んだ行の echo に出ないよう、実行時に組み立てる
        first.sendText(
            "until stty size | grep -q ' \(narrow)$'; do sleep 0.05; done; printf 'narrow-%s\\n' $((20+22))\n")
        try await first.waitUntil("narrow grid") { (first.focusedView.readScreenText() ?? "").contains("narrow-42") }
        // 折り返した行の 1 行目の 21 列目を、1 行上がって Y で上書きする。記録時の格子でないと Y は別の行に落ちる
        first.sendText("printf 'X%.0s' $(seq \(narrow + 20)); printf '\\033[AY\\033[B\\r\\n'\n")
        let marker = String(repeating: "X", count: 20) + "Y"
        try await first.waitUntil("marker drawn") { (first.focusedView.readScreenText() ?? "").contains(marker) }
        let state = first.session.state
        let paths = first.serverPaths
        first.tearDown(keepServer: true)

        let second = try await AppHarness.make(state: state, serverPaths: paths)
        defer { second.tearDown() }
        let view = second.focusedView
        try await second.waitUntil(seconds: 5, "marker replayed") { (view.readScreenText() ?? "").contains(marker) }
        let wideSurface = try #require(view.surface)
        let wide = Int(ghostty_surface_size(wideSurface).columns)
        try #require(wide >= narrow + 20)
        let joined = marker + String(repeating: "X", count: narrow - 1)
        try await second.waitUntil("reflowed line") { (view.readScreenText() ?? "").contains(joined) }
    }

    // シェル統合の OSC 133 と右プロンプト(カーソル移動で書く空きのある行)を、繋ぎ直しの再生が崩さないこと。
    // ZDOTDIR は子に届かず、Mac のユーザーの zsh の設定で動く(再現したい崩れがその設定で起きている)
    @Test func restartKeepsZshScreenWithShellIntegration() async throws {
        let shell = ShellConfig(command: ["/bin/zsh", "-i"], integration: .zsh)

        let first = try await AppHarness.make(shell: shell)
        let pane = first.session.state.activeTab.focusedPaneID
        try await first.waitUntil("shell") { first.foregroundPID(of: pane) != nil }
        try await first.waitUntil("prompt") { !(first.focusedView.readScreenText() ?? "").isEmpty }
        try await Task.sleep(for: .seconds(1))
        // zsh は bracketed paste を有効にするので、sendText の改行は貼り付けた文字になり実行されない。Return はキーで送る
        first.sendText("ls /; echo done-$((20+22))")
        first.focusedView.keyDown(with: KeyEvents.down("\r", keyCode: 36))
        first.focusedView.keyUp(with: KeyEvents.up("\r", keyCode: 36))
        try await first.waitUntil("command finished") { (first.focusedView.readScreenText() ?? "").contains("done-42") }
        try await Task.sleep(for: .seconds(1))
        let before = first.focusedView.readScreenText() ?? ""
        let state = first.session.state
        let paths = first.serverPaths
        first.tearDown(keepServer: true)

        let second = try await AppHarness.make(state: state, serverPaths: paths, shell: shell)
        defer { second.tearDown() }
        let view = second.focusedView
        try await second.waitUntil(seconds: 5, "screen replayed") { (view.readScreenText() ?? "").contains("done-42") }
        // 再生の残りと、ハーネスの大きさが前と違ったときの zsh の描き直しが落ち着くのを待つ
        try await Task.sleep(for: .seconds(1))
        let after = view.readScreenText() ?? ""
        // 最後のプロンプトは、大きさの違う繋ぎ直しになると zsh が描き直し、右プロンプトの時刻が変わるので比べない。
        // "Last login" は libghostty が中継を起動する login が直に書き、huid を通らないので作り直した後には無い
        func lines(_ text: String) -> [String] {
            var result = text.components(separatedBy: "\n").map { line in
                String(line.reversed().drop { $0 == " " }.reversed())
            }.filter { !$0.hasPrefix("Last login:") }
            while result.last == "" { result.removeLast() }
            if !result.isEmpty { result.removeLast() }
            return result
        }
        #expect(lines(after) == lines(before), "before:\n\(before)\nafter:\n\(after)")
    }

    @Test func closingPaneKillsItsServerPane() async throws {
        let app = try await AppHarness.make()
        defer { app.tearDown() }
        app.session.perform(.splitVertical)
        let closing = app.session.state.activeTab.focusedPaneID
        try await app.waitUntil("second shell") { app.foregroundPID(of: closing) != nil }
        app.session.perform(.closePane)
        try await app.waitUntilAsync("server pane gone") {
            !(try await app.server.list()).contains { $0.pane == closing.uuid }
        }
    }

    @Test func shellExitClosesPaneViaServerEvent() async throws {
        let app = try await AppHarness.make()
        defer { app.tearDown() }
        app.session.perform(.splitVertical)
        let closing = app.session.state.activeTab.focusedPaneID
        try await app.waitUntil("shell") { app.foregroundPID(of: closing) != nil }
        // 起動直後の異常終了とみなされる 250ms を越えてから終わらせる
        try await Task.sleep(for: .milliseconds(300))
        app.sendText("exit\n")
        try await app.waitUntil("pane closed") { app.session.state.panes[closing] == nil }
    }

    @Test func prefixThenPercentSplitsAndFocusesNewPane() async throws {
        let app = try await AppHarness.make()
        defer { app.tearDown() }
        let original = app.session.state.activeTab.focusedPaneID
        #expect(
            app.press(KeyEvents.defaultPrefix))
        #expect(app.keyRouter.isPrefixActive)
        #expect(app.press(KeyEvents.percent))
        #expect(!app.keyRouter.isPrefixActive)
        let panes = app.session.state.activeTab.tree.panes
        #expect(panes.count == 2)
        #expect(app.session.state.activeTab.focusedPaneID != original)
        let views = app.surfaceViews(in: app.paneArea)
        #expect(views.count == 2)
        let frames = views.map(\.frame)
        #expect(!frames[0].intersects(frames[1]))
        #expect(frames[0].minX != frames[1].minX)
        #expect(app.paneArea.subviews.contains { $0 is DividerView })
        try await app.waitUntil("second surface") { views.allSatisfy { $0.surface != nil } }
    }

    @Test func closingPaneRemovesItsView() async throws {
        let app = try await AppHarness.make()
        defer { app.tearDown() }
        app.session.perform(.splitVertical)
        let closing = app.session.state.activeTab.focusedPaneID
        let view = try #require(app.session.surfaceView(for: closing))
        app.session.perform(.closePane)
        #expect(app.session.state.activeTab.tree.panes.count == 1)
        #expect(view.superview == nil)
        #expect(app.session.surfaceView(for: closing) == nil)
    }

    @Test func typedCommandOutputAppearsOnScreen() async throws {
        let app = try await AppHarness.make()
        defer { app.tearDown() }
        let pane = app.session.state.activeTab.focusedPaneID
        try await app.waitUntil("shell") { app.foregroundPID(of: pane) != nil }
        app.sendText("printf 'HUI_TEST_%s\\n' ok\n")
        try await app.waitUntil("output") { (app.focusedView.readScreenText() ?? "").contains("HUI_TEST_ok") }
    }

    @Test func droppedFilePathIsPastedEscaped() async throws {
        let app = try await AppHarness.make()
        defer { app.tearDown() }
        let pane = app.session.state.activeTab.focusedPaneID
        try await app.waitUntil("shell") { app.foregroundPID(of: pane) != nil }
        let directory = try shortTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("drop me.txt")
        try Data().write(to: file)
        let pb = NSPasteboard(name: NSPasteboard.Name("hui-test-\(UUID().uuidString)"))
        defer { pb.releaseGlobally() }
        pb.clearContents()
        pb.writeObjects([file as NSURL])

        #expect(app.focusedView.pasteDropped(from: pb))
        try await app.waitUntil("escaped path") { (app.focusedView.readScreenText() ?? "").contains(#"drop\ me.txt"#) }
    }

    @Test func dropWithoutSurfaceIsRefused() {
        let view = SurfaceView(paneID: PaneID(), backgroundColor: .black)
        let pb = NSPasteboard(name: NSPasteboard.Name("hui-test-\(UUID().uuidString)"))
        defer { pb.releaseGlobally() }
        pb.clearContents()
        pb.setString("x", forType: .string)
        #expect(!view.pasteDropped(from: pb))
    }

    @Test func osc7UpdatesCwdForNewTabsAndWorkspaceName() async throws {
        let app = try await AppHarness.make()
        defer { app.tearDown() }
        let first = app.session.state.activeTab.focusedPaneID
        try await app.waitUntil("shell") { app.foregroundPID(of: first) != nil }
        app.sendText("printf '\\033]7;file://localhost/private/tmp\\033\\\\'\n")
        try await app.waitUntil("pwd") { app.session.state.panes[first]?.cwd == "/private/tmp" }
        app.session.perform(.newTab)
        #expect(app.session.state.focusedPane.cwd == "/private/tmp")
        #expect(app.session.name(of: app.session.state.activeWorkspace) == "tmp")
    }

    // 並列に走る別 suite が AppHarness を作ると共有の GhosttyApp.delegate はそちらへ移る。
    // surface 単位の通知は、その surface を持つ Session に届かなければならない
    @Test func osc7ReachesTheSessionOwningTheSurfaceWhileAnotherSessionIsAlive() async throws {
        let app = try await AppHarness.make()
        defer { app.tearDown() }
        let other = try await AppHarness.make()
        defer { other.tearDown() }
        let first = app.session.state.activeTab.focusedPaneID
        try await app.waitUntil("shell") { app.foregroundPID(of: first) != nil }
        app.sendText("printf '\\033]7;file://localhost/private/tmp\\033\\\\'\n")
        try await app.waitUntil("pwd") { app.session.state.panes[first]?.cwd == "/private/tmp" }
        #expect(other.session.state.panes.values.allSatisfy { $0.cwd != "/private/tmp" })
    }

    @Test func programStatusReportDrivesAgentState() async throws {
        let app = try await AppHarness.make()
        defer { app.tearDown() }
        app.startAgentMonitor()
        let pane = app.session.state.activeTab.focusedPaneID
        try await app.waitUntil("shell") { app.foregroundPID(of: pane) != nil }

        app.sendText("printf '\\033]7501;state=working:app=claude-code\\033\\\\'\n")
        try await app.waitUntil("working claude") {
            app.session.state.panes[pane]?.agent.map {
                $0.kind == .claude && $0.state == .working && $0.app == "claude-code"
            } == true
        }
        app.sendText("printf '\\033]7501;state=blocked:app=my-agent\\033\\\\'\n")
        try await app.waitUntil("blocked other") {
            app.session.state.panes[pane]?.agent.map {
                $0.kind == .other && $0.state == .blocked && $0.app == "my-agent"
            } == true
        }
        app.sendText("printf '\\033]7501;state=clear\\033\\\\'\n")
        try await app.waitUntil("cleared") { app.session.state.panes[pane]?.agent == nil }
    }

    @Test func foregroundProcessNameFollowsTheShell() async throws {
        let app = try await AppHarness.make()
        defer { app.tearDown() }
        let pane = app.session.state.activeTab.focusedPaneID
        try await app.waitUntil("shell name") { app.session.state.panes[pane]?.processName != nil }
        let shell = try #require(app.session.state.panes[pane]?.processName)
        #expect(shell != "huid")
        app.sendText("sleep 30\n")
        try await app.waitUntil("sleep") { app.session.state.panes[pane]?.processName == "sleep" }
        // ghostty_surface_text は制御文字を端末へ流さないので、^C はキーとして送る
        app.focusedView.sendKey(
            KeyEvents.down("\u{03}", ignoringModifiers: "c", keyCode: KeyEvents.keyCodeC, flags: .control))
        try await app.waitUntil("shell again") { app.session.state.panes[pane]?.processName == shell }
    }

    /// Done のペインにフォーカスを移すと既読(idle)になること。タイマー無しでもフォーカスの変化で起きる
    @Test func focusingADonePaneMarksItSeen() async throws {
        let app = try await AppHarness.make()
        defer { app.tearDown() }
        app.startAgentMonitor()
        let first = app.session.state.activeTab.focusedPaneID
        try await app.waitUntil("shell") { app.foregroundPID(of: first) != nil }
        app.sendText(
            "printf '\\033]7501;state=working:app=claude-code\\033\\\\'; sleep 2; printf '\\033]7501;state=idle:app=claude-code\\033\\\\'\n"
        )
        try await app.waitUntil("working") { app.session.state.panes[first]?.agent?.state == .working }
        app.session.perform(.newWorkspace)
        let second = app.session.state.activeTab.focusedPaneID
        #expect(second != first)
        try await app.waitUntil("done while unfocused") { app.session.state.panes[first]?.agent?.state == .done }
        app.session.focus(first)
        try await app.waitUntil("seen") { app.session.state.panes[first]?.agent?.state == .idle }
    }

    /// error で止まったペインはフォーカスを移すと既読(idle)になり、agent が同じ error を報告し直しても needs you に戻らないこと
    @Test func focusingAnErroredPaneMarksItSeen() async throws {
        let app = try await AppHarness.make()
        defer { app.tearDown() }
        app.startAgentMonitor()
        let first = app.session.state.activeTab.focusedPaneID
        try await app.waitUntil("shell") { app.foregroundPID(of: first) != nil }
        app.sendText(
            "printf '\\033]7501;state=working:app=claude-code\\033\\\\'; sleep 2; printf '\\033]7501;state=error:app=claude-code\\033\\\\'\n"
        )
        try await app.waitUntil("working") { app.session.state.panes[first]?.agent?.state == .working }
        app.session.perform(.newWorkspace)
        try await app.waitUntil("error while unfocused") { app.session.state.panes[first]?.agent?.state == .blocked }
        app.session.focus(first)
        try await app.waitUntil("seen") { app.session.state.panes[first]?.agent?.state == .idle }
        // msg は "again" の base64
        app.sendText("printf '\\033]7501;state=error:app=claude-code:msg=YWdhaW4\\033\\\\'\n")
        try await app.waitUntil("reported again") { app.session.programStatus(of: first)?.msg == "again" }
        #expect(app.session.state.panes[first]?.agent?.state == .idle)
    }

    /// hui が背面なら、フォーカスペインで終わっても done のまま残り、hui が前面に戻った時点で既読(idle)になること
    @Test func finishingWhileAppIsInactiveStaysDoneUntilAppBecomesActive() async throws {
        let app = try await AppHarness.make()
        defer { app.tearDown() }
        app.startAgentMonitor()
        let pane = app.session.state.activeTab.focusedPaneID
        try await app.waitUntil("shell") { app.foregroundPID(of: pane) != nil }
        app.appActive = false
        app.sendText(
            "printf '\\033]7501;state=working:app=claude-code\\033\\\\'; sleep 1; printf '\\033]7501;state=idle:app=claude-code\\033\\\\'\n"
        )
        try await app.waitUntil("working") { app.session.state.panes[pane]?.agent?.state == .working }
        try await app.waitUntil("done while inactive") { app.session.state.panes[pane]?.agent?.state == .done }
        app.appActive = true
        NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: NSApp)
        try await app.waitUntil("seen") { app.session.state.panes[pane]?.agent?.state == .idle }
    }

    /// hui が前面でフォーカスペインを見ている最中に終わると、done を経ずに idle になること
    @Test func finishingWhileWatchedBecomesIdleImmediately() async throws {
        let app = try await AppHarness.make()
        defer { app.tearDown() }
        app.startAgentMonitor()
        let pane = app.session.state.activeTab.focusedPaneID
        try await app.waitUntil("shell") { app.foregroundPID(of: pane) != nil }
        app.sendText(
            "printf '\\033]7501;state=working:app=claude-code\\033\\\\'; sleep 1; printf '\\033]7501;state=idle:app=claude-code\\033\\\\'\n"
        )
        try await app.waitUntil("working") { app.session.state.panes[pane]?.agent?.state == .working }
        try await app.waitUntil("idle") { app.session.state.panes[pane]?.agent?.state == .idle }
        #expect(app.session.state.panes[pane]?.agent?.state == .idle)
    }

    /// hui が前面でフォーカスペインの入力待ちにそのまま返答すると、フォーカスが動かなくても request の通知が消えること
    @Test func answeringAWatchedRequestRemovesItsNotification() async throws {
        let app = try await AppHarness.make()
        defer { app.tearDown() }
        let notifier = NotifierSpy()
        app.startAgentMonitor(notifier: notifier)
        let pane = app.session.state.activeTab.focusedPaneID
        try await app.waitUntil("shell") { app.foregroundPID(of: pane) != nil }
        app.sendText(
            "printf '\\033]7501;state=blocked:app=claude-code\\033\\\\'; sleep 1; printf '\\033]7501;state=working:app=claude-code\\033\\\\'; sleep 2\n"
        )
        try await app.waitUntil("request posted") {
            notifier.posted.contains { $0.pane == pane && $0.notice.title == "Claude Code needs you" }
        }
        #expect(notifier.removed.isEmpty)
        try await app.waitUntil("working") { app.session.state.panes[pane]?.agent?.state == .working }
        try await app.waitUntil("request removed") { notifier.removed == [pane] }
    }

    /// 入力待ちのまま agent が居なくなったら、答える相手が無いので request の通知が消えること
    @Test func losingABlockedAgentRemovesItsNotification() async throws {
        let app = try await AppHarness.make()
        defer { app.tearDown() }
        let notifier = NotifierSpy()
        app.startAgentMonitor(notifier: notifier)
        let pane = app.session.state.activeTab.focusedPaneID
        try await app.waitUntil("shell") { app.foregroundPID(of: pane) != nil }
        app.sendText("printf '\\033]7501;state=blocked:app=claude-code\\033\\\\'\n")
        try await app.waitUntil("request posted") { notifier.posted.contains { $0.pane == pane } }
        app.sendText("printf '\\033]7501;state=clear\\033\\\\'\n")
        try await app.waitUntil("cleared") { app.session.state.panes[pane]?.agent == nil }
        try await app.waitUntil("request removed") { notifier.removed == [pane] }
    }

    @Test func programStatusIsRestoredFromHuidWhenSessionIsRecreated() async throws {
        let first = try await AppHarness.make()
        let pane = first.session.state.activeTab.focusedPaneID
        try await first.waitUntil("shell") { first.foregroundPID(of: pane) != nil }
        first.sendText("printf '\\033]7501;state=working:app=claude-code\\033\\\\'\n")
        try await first.waitUntil("record") { first.session.programStatus(of: pane)?.state == "working" }
        let state = first.session.state
        let paths = first.serverPaths
        first.tearDown(keepServer: true)

        let second = try await AppHarness.make(state: state, serverPaths: paths)
        defer { second.tearDown() }
        // 繋ぎ直しても huid は今の記録を流さないので、起動時の list の返事から取る
        second.session.killOrphanedPanes()
        second.startAgentMonitor()
        try await second.waitUntil("restored") {
            second.session.state.panes[pane]?.agent.map {
                $0.kind == .claude && $0.state == .working && $0.app == "claude-code"
            } == true
        }
    }

    @Test func processNameIsRestoredFromHuidWhenSessionIsRecreated() async throws {
        let first = try await AppHarness.make()
        let pane = first.session.state.activeTab.focusedPaneID
        try await first.waitUntil("shell") { first.foregroundPID(of: pane) != nil }
        first.sendText("sleep 30\n")
        try await first.waitUntil("sleep") { first.session.state.panes[pane]?.processName == "sleep" }
        // 保存形には名前が載らないので、持ち越さずに list から得ることを確かめる
        var state = first.session.state
        state.updatePane(pane) { $0.processName = nil }
        let paths = first.serverPaths
        first.tearDown(keepServer: true)

        let second = try await AppHarness.make(state: state, serverPaths: paths)
        defer { second.tearDown() }
        second.session.killOrphanedPanes()
        try await second.waitUntil("restored") { second.session.state.panes[pane]?.processName == "sleep" }
    }

    @Test func notifyWhenDoneIsRefusedAtThePromptAndMarksARunningCommand() async throws {
        let app = try await AppHarness.make()
        defer { app.tearDown() }
        let beeps = BeepCounter()
        beeps.install(on: app.session)
        let notifier = NotifierSpy()
        app.startAgentMonitor(notifier: notifier)
        let pane = app.session.state.activeTab.focusedPaneID
        try await app.waitUntil("shell name") { app.session.state.panes[pane]?.processName != nil }
        app.session.perform(.notifyWhenDone)
        try await app.waitUntil("refused") { beeps.count == 1 }
        #expect(app.session.state.panes[pane]?.watching == false)
        // harness の bash はシェル統合なしで OSC 133 を出さないので、コマンドの始まりと終わりを自分で打たせる
        app.sendText("printf '\\033]133;C\\007'; sleep 5; printf '\\033]133;D;0\\007'\n")
        try await app.waitUntil("sleep") { app.session.state.panes[pane]?.processName == "sleep" }
        try await armNotifyWhenDone(app, pane: pane, beeps: beeps)
        // 見ているペインの done は AgentMonitor が post しないので、見ていない状態にして終わらせる
        app.appActive = false
        try await app.waitUntil("working row") {
            app.session.state.panes[pane]?.agent.map { $0.kind == .other && $0.state == .working && $0.app == "sleep" }
                == true
        }
        let beepsWhenArmed = beeps.count
        try await app.waitUntil("finished") { app.session.state.panes[pane]?.watching == false }
        try await app.waitUntil("done row") {
            app.session.state.panes[pane]?.agent.map {
                $0.state == .done && $0.summary == "sleep finished" && $0.failed == false && $0.kind == .other
            } == true
        }
        #expect(beeps.count == beepsWhenArmed)
        #expect(notifier.posted.isEmpty)
        // 見ると消える。フォーカスは動かないので、前面に戻ったことで既読にする
        app.session.focus(pane)
        app.appActive = true
        NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: NSApp)
        try await app.waitUntil("row gone") { app.session.state.panes[pane]?.agent == nil }
    }

    /// 見ているペインで終わっても Done の行を作り、macOS の通知と同じく次に見たときに消えること
    @Test func doneRowStaysInTheWatchedPaneUntilSeenAgain() async throws {
        let app = try await AppHarness.make()
        defer { app.tearDown() }
        let beeps = BeepCounter()
        beeps.install(on: app.session)
        app.startAgentMonitor(notifier: NotifierSpy())
        let pane = app.session.state.activeTab.focusedPaneID
        try await app.waitUntil("shell") { app.foregroundPID(of: pane) != nil }
        app.sendText("printf '\\033]133;C\\007'; sleep 3; printf '\\033]133;D;2\\007'\n")
        try await app.waitUntil("sleep") { app.session.state.panes[pane]?.processName == "sleep" }
        try await armNotifyWhenDone(app, pane: pane, beeps: beeps)
        try await app.waitUntil("done row while seen") {
            app.session.state.panes[pane]?.agent.map {
                $0.state == .done && $0.summary == "sleep failed (exit 2)" && $0.failed
            } == true
        }
        NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: NSApp)
        try await app.waitUntil("row gone") { app.session.state.panes[pane]?.agent == nil }
    }

    /// 見張っているコマンド(sbx)の中で agent が idle を報告しても、app が変わった時点で作り直すので done にならないこと
    @Test func appChangeIsNotADone() async throws {
        let app = try await AppHarness.make()
        defer { app.tearDown() }
        let notifier = NotifierSpy()
        app.startAgentMonitor(notifier: notifier)
        let pane = app.session.state.activeTab.focusedPaneID
        try await app.waitUntil("shell") { app.foregroundPID(of: pane) != nil }
        app.appActive = false
        // 記録の持ち主が前景から外れて掃除されないよう、2 つの報告と sleep を 1 つの子に収める
        app.sendText(
            "sh -c \"printf '\\033]7501;state=working:app=sbx\\033\\\\\\\\'; sleep 1; printf '\\033]7501;state=idle:app=claude-code\\033\\\\\\\\'; sleep 30\"\n"
        )
        try await app.waitUntil("agent idle") {
            app.session.state.panes[pane]?.agent.map { $0.app == "claude-code" && $0.state == .idle } == true
        }
        #expect(notifier.posted.isEmpty)
    }

    @Test func watchingIsRestoredFromHuidWhenSessionIsRecreated() async throws {
        let first = try await AppHarness.make()
        let beeps = BeepCounter()
        beeps.install(on: first.session)
        let pane = first.session.state.activeTab.focusedPaneID
        try await first.waitUntil("shell") { first.foregroundPID(of: pane) != nil }
        first.sendText("printf '\\033]133;C\\007'; sleep 30; printf '\\033]133;D;0\\007'\n")
        try await first.waitUntil("sleep") { first.session.state.panes[pane]?.processName == "sleep" }
        try await armNotifyWhenDone(first, pane: pane, beeps: beeps)
        // 保存形には指定が載らないので、持ち越さずに list から得ることを確かめる
        var state = first.session.state
        state.updatePane(pane) { $0.watching = false }
        let paths = first.serverPaths
        first.tearDown(keepServer: true)

        let second = try await AppHarness.make(state: state, serverPaths: paths)
        defer { second.tearDown() }
        second.session.killOrphanedPanes()
        try await second.waitUntil("restored") { second.session.state.panes[pane]?.watching == true }
    }

    /// huid が C を読むのと sleep を前景に見るのとの順は決まらないので、断られたら送り直す。
    /// perform は手元の watching で向きを決めるので、返事を待たずに送り直すと 2 度目が指定を取り消しうる
    private func armNotifyWhenDone(_ app: AppHarness, pane: PaneID, beeps: BeepCounter) async throws {
        for _ in 0..<20 {
            let before = beeps.count
            app.session.perform(.notifyWhenDone)
            try await app.waitUntil("reply to watch") {
                beeps.count > before || app.session.state.panes[pane]?.watching == true
            }
            if app.session.state.panes[pane]?.watching == true { return }
            try await Task.sleep(for: .milliseconds(100))
        }
        throw WaitTimeout(description: "notify_when_done was refused every time")
    }

    @Test func allPanesGetSurfacesWithoutBeingShown() async throws {
        let app = try await AppHarness.make()
        defer { app.tearDown() }
        let shown = app.session.state.activeTab.focusedPaneID
        app.session.perform(.newWorkspace)
        let hidden = app.session.state.activeTab.focusedPaneID
        app.session.perform(.previousWorkspace)
        #expect(app.session.state.activeTab.focusedPaneID == shown)
        try await app.waitUntil("surfaces for every workspace") {
            return app.session.surfaceView(for: shown)?.surface != nil
                && app.session.surfaceView(for: hidden)?.surface != nil
                && app.foregroundPID(of: hidden) != nil
        }
        #expect(app.session.surfaceView(for: hidden)?.isHidden == true)
        #expect(app.session.surfaceView(for: shown)?.isHidden == false)
        // 隠れたペインが resize のたびに swap chain を作り直さないこと
        #expect(app.session.surfaceView(for: hidden)?.layer?.needsDisplayOnBoundsChange == false)
        #expect(app.session.surfaceView(for: shown)?.layer?.needsDisplayOnBoundsChange == true)
    }

    @Test func zoomShowsOnlyTheFocusedPane() async throws {
        let app = try await AppHarness.make()
        defer { app.tearDown() }
        app.session.perform(.splitVertical)
        #expect(app.surfaceViews(in: app.paneArea).count == 2)
        app.session.perform(.zoom)
        #expect(app.surfaceViews(in: app.paneArea).count == 1)
        #expect(app.surfaceViews(in: app.paneArea).first?.paneID == app.session.state.activeTab.focusedPaneID)
        app.session.perform(.zoom)
        #expect(app.surfaceViews(in: app.paneArea).count == 2)
    }

    @Test func paneDropKeepsSurfaces() async throws {
        let app = try await AppHarness.make()
        defer { app.tearDown() }
        let a = app.session.state.activeTab.focusedPaneID
        app.session.perform(.splitVertical)
        let b = app.session.state.activeTab.focusedPaneID
        #expect(a != b)
        let viewA = try #require(app.session.surfaceView(for: a))
        let viewB = try #require(app.session.surfaceView(for: b))

        app.session.dropPane(a, on: b, zone: .swap)
        #expect(app.session.state.activeTab.tree.panes == [b, a])
        #expect(app.session.surfaceView(for: a) === viewA)
        #expect(app.session.surfaceView(for: b) === viewB)
        #expect(app.session.state.activeTab.focusedPaneID == a)
    }

    @Test func paneDropAcrossTabsKeepsSurfacesAndActivatesTargetTab() async throws {
        let app = try await AppHarness.make()
        defer { app.tearDown() }
        let a = app.session.state.activeTab.focusedPaneID
        app.session.perform(.splitVertical)
        let tab1 = app.session.state.activeTab.id
        app.session.perform(.newTab)
        let c = app.session.state.activeTab.focusedPaneID
        let tab2 = app.session.state.activeTab.id
        let viewA = try #require(app.session.surfaceView(for: a))

        #expect(app.session.dropPane(a, on: c, zone: .edge(.right)))
        #expect(app.session.state.activeTab.id == tab2)
        #expect(app.session.state.activeTab.tree.panes == [c, a])
        #expect(app.session.state.tab(tab1)?.tree.panes.count == 1)
        #expect(app.session.surfaceView(for: a) === viewA)
        #expect(Set(app.surfaceViews(in: app.paneArea).map(\.paneID)) == [a, c])
    }

    @Test func movePaneToNewTabKeepsSurface() async throws {
        let app = try await AppHarness.make()
        defer { app.tearDown() }
        let a = app.session.state.activeTab.focusedPaneID
        app.session.perform(.splitVertical)
        let viewA = try #require(app.session.surfaceView(for: a))
        #expect(app.session.movePaneToNewTab(a))
        #expect(app.session.state.activeWorkspace.tabs.count == 2)
        #expect(app.session.state.activeTab.tree == .leaf(a))
        #expect(app.session.surfaceView(for: a) === viewA)
        #expect(app.surfaceViews(in: app.paneArea).map(\.paneID) == [a])
    }

    @Test func cancelReturnsToSourceTab() async throws {
        let app = try await AppHarness.make()
        defer { app.tearDown() }
        let a = app.session.state.activeTab.focusedPaneID
        let tab1 = app.session.state.activeTab.id
        app.session.perform(.newTab)
        let tab2 = app.session.state.activeTab.id
        app.session.selectTab(tab1)
        let view = try #require(app.session.surfaceView(for: a))
        app.paneArea.beginPaneDragForTesting(pane: a, at: view.convert(NSPoint(x: 10, y: 10), to: nil))
        app.session.selectTab(tab2)
        #expect(app.session.state.activeTab.id == tab2)
        app.paneArea.cancelPaneDragForTesting()
        #expect(app.session.state.activeTab.id == tab1)
        #expect(app.session.tabDropHover == nil)
    }

    @Test func windowFocusIsMirroredToSurfaces() async throws {
        let app = try await AppHarness.make()
        defer { app.tearDown() }
        app.session.perform(.splitVertical)
        let focused = app.session.state.activeTab.focusedPaneID
        app.session.setWindowFocused(true)
        for (id, view) in app.session.state.panes.keys.compactMap({ id in
            app.session.surfaceView(for: id).map { (id, $0) }
        }) {
            #expect(view.focused == (id == focused))
        }
        app.session.setWindowFocused(false)
        for id in app.session.state.panes.keys {
            #expect(app.session.surfaceView(for: id)?.focused == false)
        }
    }

    @Test func windowFocusRoundTripKeepsNameFieldOutsidePanes() async throws {
        let app = try await AppHarness.make()
        defer { app.tearDown() }
        let window = try #require(app.windowController.window)
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 100, height: 20))
        window.contentView?.addSubview(field)
        defer { field.removeFromSuperview() }
        #expect(window.makeFirstResponder(field))
        let fieldHasFocus = { ((window.firstResponder as? NSView)?.isDescendant(of: field)) == true }
        #expect(fieldHasFocus())

        app.session.setWindowFocused(false)
        app.session.setWindowFocused(true)
        #expect(fieldHasFocus())
        #expect(!app.focusedView.focused)

        app.session.restoreFocus()
        #expect(window.firstResponder === app.focusedView)
        #expect(app.focusedView.focused)
    }

    @Test func snapshotChangesOnLayoutButNotOnTitles() async throws {
        let app = try await AppHarness.make()
        defer { app.tearDown() }
        var received: [SessionSnapshot] = []
        app.session.onSnapshotChanged = { received.append($0) }

        app.session.perform(.splitVertical)
        app.session.perform(.newTab)
        app.session.perform(.nextTab)
        #expect(received.count == 3)

        app.session.perform(.newWorkspace)
        #expect(received.count == 4)
        #expect(received.last?.workspaces.count == 2)
        #expect(received.last?.activeIndex == 1)

        app.session.perform(.previousWorkspace)
        #expect(received.count == 5)
        #expect(received.last?.activeIndex == 0)

        app.session.flushSnapshot()
        #expect(received.count == 5)

        app.session.surface(app.session.state.activeTab.focusedPaneID, didSetTitle: "new title")
        try await Task.sleep(for: .milliseconds(100))
        app.session.flushSnapshot()
        #expect(received.count == 5)
    }

    @Test func movingWorkspaceReordersAndNotifiesSnapshot() async throws {
        let app = try await AppHarness.make()
        defer { app.tearDown() }
        app.session.perform(.newWorkspace)
        let ids = app.session.state.workspaces.map(\.id)
        var received: [SessionSnapshot] = []
        app.session.onSnapshotChanged = { received.append($0) }

        app.session.moveNode(.space(ids[1]), to: nil, at: 0)
        #expect(app.session.state.workspaces.map(\.id) == [ids[1], ids[0]])
        #expect(app.session.state.activeWorkspaceID == ids[1])
        #expect(received.count == 1)
        #expect(received.last?.activeIndex == 0)

        app.session.moveNode(.space(ids[1]), to: nil, at: 0)
        #expect(received.count == 1)
    }

    @Test func directoryOperationsNotifySnapshotAndKeepLeafOrder() async throws {
        let app = try await AppHarness.make()
        defer { app.tearDown() }
        app.session.perform(.newWorkspace)
        let ids = app.session.state.workspaces.map(\.id)
        var received: [SessionSnapshot] = []
        app.session.onSnapshotChanged = { received.append($0) }

        let dir = try #require(app.session.wrapInDirectory(ids[0], name: "work"))
        #expect(received.count == 1)
        #expect(app.session.state.tree.rows.count == 3)
        guard case .directory? = received.last?.items.first else {
            Issue.record("first item is not a directory")
            return
        }

        app.session.toggleDirectory(dir)
        #expect(received.count == 2)
        guard case .directory(_, let collapsed, _)? = received.last?.items.first else {
            Issue.record("first item is not a directory")
            return
        }
        #expect(collapsed)

        app.session.renameDirectory(dir, name: "w2")
        #expect(received.count == 3)
        app.session.renameDirectory(dir, name: "")
        #expect(received.count == 3)

        app.session.dissolveDirectory(dir)
        #expect(received.count == 4)
        #expect(app.session.state.workspaces.map(\.id) == ids)
    }

    @Test func renamingWorkspaceNotifiesSnapshotAndEmptyNameRestoresDerivedName() async throws {
        let app = try await AppHarness.make()
        defer { app.tearDown() }
        let id = app.session.state.activeWorkspaceID
        var current: Workspace { app.session.state.activeWorkspace }
        let derived = app.session.name(of: current)
        var received: [SessionSnapshot] = []
        app.session.onSnapshotChanged = { received.append($0) }

        app.session.renameWorkspace(id, name: "work")
        #expect(received.count == 1)
        #expect(received.last?.workspaces.first?.customName == "work")
        #expect(app.session.name(of: current) == "work")
        #expect(app.session.derivedName(of: current) == derived)

        app.session.renameWorkspace(id, name: "")
        #expect(received.count == 2)
        #expect(received.last?.workspaces.first?.customName == nil)
        #expect(app.session.name(of: current) == derived)
    }

    @Test func movingTabRenumbersAndKeepsActive() async throws {
        let app = try await AppHarness.make()
        defer { app.tearDown() }
        app.session.perform(.newTab)
        app.session.perform(.newTab)
        let ids = app.session.state.activeWorkspace.tabs.map(\.id)
        var received: [SessionSnapshot] = []
        app.session.onSnapshotChanged = { received.append($0) }

        app.session.moveTab(ids[2], to: 0)
        let ws = app.session.state.activeWorkspace
        #expect(ws.tabs.map(\.id) == [ids[2], ids[0], ids[1]])
        #expect(ws.activeTabID == ids[2])
        #expect(ws.tabs.map { app.session.state.displayName(of: $0, in: ws) } == ["1", "2", "3"])
        #expect(received.count == 1)
        #expect(received.last?.workspaces[0].activeTab == 0)
        #expect(app.surfaceViews(in: app.paneArea).count == 1)
    }

    private func dividerGreen(_ divider: NSView) -> CGFloat? {
        divider.layer?.backgroundColor.flatMap { NSColor(cgColor: $0) }?.usingColorSpace(.sRGB)?.greenComponent
    }

    @Test func reloadConfigRefreshesColors() async throws {
        let app = try await AppHarness.make()
        defer { app.tearDown() }
        let ghostty = app.session.ghostty
        let file = try #require(ghostty.extraConfigFile)
        app.session.perform(.splitVertical)
        try await app.waitUntil("divider") { app.paneArea.subviews.contains { $0 is DividerView } }
        let divider = try #require(app.paneArea.subviews.first { $0 is DividerView })
        let before = ghostty.focusBorderColor
        try (GhosttyTestConfig.contents + "palette = 4=#ff0000\npalette = 7=#00ff00\n").write(
            to: file, atomically: true, encoding: .utf8)
        defer {
            try? GhosttyTestConfig.contents.write(to: file, atomically: true, encoding: .utf8)
            ghostty.reloadConfig()
        }
        ghostty.reloadConfig()
        #expect(ghostty.focusBorderColor != before)
        #expect(ghostty.focusBorderColor.usingColorSpace(.sRGB)?.redComponent == 1)
        #expect(ghostty.dividerColor.usingColorSpace(.sRGB)?.greenComponent == 1)
        app.session.reloadConfig()
        try await app.waitUntil("divider repainted") { dividerGreen(divider) == 1 }
    }

    @Test func reloadConfigRepaintsColorsWhenConfigTomlIsBroken() async throws {
        let app = try await AppHarness.make()
        defer { app.tearDown() }
        let ghostty = app.session.ghostty
        let file = try #require(ghostty.extraConfigFile)
        app.session.perform(.splitVertical)
        try await app.waitUntil("divider") { app.paneArea.subviews.contains { $0 is DividerView } }
        let divider = try #require(app.paneArea.subviews.first { $0 is DividerView })
        try (GhosttyTestConfig.contents + "palette = 7=#00ff00\n").write(to: file, atomically: true, encoding: .utf8)
        let configFile = ConfigPaths.configFile(in: app.session.configDirectory)
        defer {
            try? FileManager.default.removeItem(at: configFile)
            try? GhosttyTestConfig.contents.write(to: file, atomically: true, encoding: .utf8)
            ghostty.reloadConfig()
        }
        try Data("[keys\n".utf8).write(to: configFile)
        var failed = 0
        app.session.onConfigReloadFailed = { _ in failed += 1 }
        app.session.reloadConfig()
        #expect(failed == 1)
        try await app.waitUntil("divider repainted") { dividerGreen(divider) == 1 }
    }

    @Test func reloadConfigKeepsSurfacesAlive() async throws {
        let app = try await AppHarness.make()
        defer { app.tearDown() }
        let pane = app.session.state.activeTab.focusedPaneID
        try await app.waitUntil("shell") { app.foregroundPID(of: pane) != nil }
        let surface = app.focusedView.surface
        app.session.ghostty.reloadConfig()
        #expect(app.focusedView.surface == surface)
        app.sendText("echo re-load-ok\n")
        try await app.waitUntil("echo output") { (app.focusedView.readScreenText() ?? "").contains("re-load-ok") }
    }

    @Test func reloadConfigAppliesNewPrefix() async throws {
        let app = try await AppHarness.make()
        defer { app.tearDown() }
        var reloaded = 0
        app.session.onConfigReloaded = { reloaded += 1 }
        app.session.onConfigReloadFailed = { Issue.record("unexpected failure: \($0)") }
        try Data("[keys]\nprefix = \"ctrl+a\"\n".utf8).write(
            to: ConfigPaths.configFile(in: app.session.configDirectory))
        app.session.reloadConfig()
        #expect(reloaded == 1)
        #expect(app.session.config.keymap.prefix == KeyChord(modifiers: [.ctrl], key: .character("a")))
        #expect(
            !app.press(KeyEvents.defaultPrefix))
        #expect(!app.keyRouter.isPrefixActive)
        #expect(
            app.press(KeyEvents.down("\u{01}", ignoringModifiers: "a", keyCode: KeyEvents.keyCodeA, flags: .control)))
        #expect(app.keyRouter.isPrefixActive)
    }

    @Test func reloadConfigKeepsCurrentConfigOnError() async throws {
        let app = try await AppHarness.make()
        defer { app.tearDown() }
        try Data("[keys]\nprefix = \"ctrl+a\"\n".utf8).write(
            to: ConfigPaths.configFile(in: app.session.configDirectory))
        app.session.reloadConfig()
        let current = app.session.config
        var failure: ConfigError?
        app.session.onConfigReloaded = { Issue.record("unexpected success") }
        app.session.onConfigReloadFailed = { failure = $0 }
        try Data("[keys]\nbogus = \"prefix+q\"\n".utf8).write(
            to: ConfigPaths.configFile(in: app.session.configDirectory))
        app.session.reloadConfig()
        #expect(failure == .unknownAction("bogus"))
        #expect(app.session.config == current)
    }

    @Test func prefixBracketEntersCopyModeAndQLeaves() async throws {
        let app = try await AppHarness.make()
        defer { app.tearDown() }
        try await app.waitUntil("surface") { app.focusedView.surface != nil }
        #expect(
            app.press(KeyEvents.defaultPrefix))
        #expect(app.press(KeyEvents.down("[", keyCode: KeyEvents.keyCodeBracketLeft)))
        let border = try #require(app.paneArea.subviews.first { $0 is CopyModeBorderView })
        #expect(!border.isHidden)
        #expect(app.session.copyModePane == app.session.state.activeTab.focusedPaneID)
        #expect(app.focusedView.copyCursorFrame != nil)
        #expect(app.press(KeyEvents.down("j", keyCode: KeyEvents.keyCodeJ)))  // 端末へは流れない
        #expect(app.press(KeyEvents.down(" ", keyCode: KeyEvents.keyCodeSpace)))
        #expect(app.focusedView.copyCursorFrame == nil)
        #expect(ghostty_surface_has_selection(app.focusedView.surface!))
        #expect(app.press(KeyEvents.down("q", keyCode: KeyEvents.keyCodeQ)))
        #expect(app.session.copyModePane == nil)
        #expect(border.isHidden)
        #expect(!ghostty_surface_has_selection(app.focusedView.surface!))
        #expect(!app.press(KeyEvents.down("j", keyCode: KeyEvents.keyCodeJ)))  // 抜けたら端末へ
    }

    @Test func enteringCopyModeClearsExistingSelection() async throws {
        let app = try await AppHarness.make()
        defer { app.tearDown() }
        try await app.waitUntil("surface") { app.focusedView.surface != nil }
        // プロンプトが出れば select_all が選択を作れる。それまでは何も選ばれない
        try await app.waitUntil("selection") {
            _ = ghostty_surface_binding_action(app.focusedView.surface!, "select_all", 10)
            return ghostty_surface_has_selection(app.focusedView.surface!)
        }
        #expect(
            app.press(KeyEvents.defaultPrefix))
        #expect(app.press(KeyEvents.down("[", keyCode: KeyEvents.keyCodeBracketLeft)))
        #expect(!ghostty_surface_has_selection(app.focusedView.surface!))
        app.session.endCopyMode()
    }

    @Test func focusChangeEndsCopyMode() async throws {
        let app = try await AppHarness.make()
        defer { app.tearDown() }
        try await app.waitUntil("surface") { app.focusedView.surface != nil }
        #expect(
            app.press(KeyEvents.defaultPrefix))
        #expect(app.press(KeyEvents.percent))
        let second = app.session.state.activeTab.focusedPaneID
        let first = app.session.state.activeTab.tree.panes.first { $0 != second }!
        try await app.waitUntil("second surface") { app.focusedView.surface != nil }
        #expect(
            app.press(KeyEvents.defaultPrefix))
        #expect(app.press(KeyEvents.down("[", keyCode: KeyEvents.keyCodeBracketLeft)))
        #expect(app.session.copyModePane == second)
        app.session.focus(first)
        #expect(app.session.copyModePane == nil)
        #expect(app.session.surfaceView(for: second)?.copyCursorFrame == nil)
        #expect(!app.press(KeyEvents.down("j", keyCode: KeyEvents.keyCodeJ)))
    }

    @Test func closingCopyModePaneEndsCopyMode() async throws {
        let app = try await AppHarness.make()
        defer { app.tearDown() }
        try await app.waitUntil("surface") { app.focusedView.surface != nil }
        #expect(
            app.press(KeyEvents.defaultPrefix))
        #expect(app.press(KeyEvents.down("[", keyCode: KeyEvents.keyCodeBracketLeft)))
        let pane = app.session.state.activeTab.focusedPaneID
        app.session.closePane(pane)
        #expect(app.session.copyModePane == nil)
        try await app.waitUntil("replacement surface") { app.focusedView.surface != nil }
        #expect(!app.press(KeyEvents.down("j", keyCode: KeyEvents.keyCodeJ)))
    }

    @Test func copyModeShowsCursorViewOverFocusedPane() async throws {
        let app = try await AppHarness.make()
        defer { app.tearDown() }
        try await app.waitUntil("surface") { app.focusedView.surface != nil }
        #expect(
            app.press(KeyEvents.defaultPrefix))
        #expect(app.press(KeyEvents.down("[", keyCode: KeyEvents.keyCodeBracketLeft)))
        let cursor = try #require(app.paneArea.subviews.first { $0 is CopyCursorView })
        #expect(!cursor.isHidden)
        #expect(app.focusedView.frame.contains(cursor.frame))
        #expect(app.press(KeyEvents.down(" ", keyCode: KeyEvents.keyCodeSpace)))
        #expect(cursor.isHidden)
        #expect(app.press(KeyEvents.down("q", keyCode: KeyEvents.keyCodeQ)))
        #expect(cursor.isHidden)
    }

    private func enterCopyModeWithNeedleOutput(_ app: AppHarness) async throws {
        let pane = app.session.state.activeTab.focusedPaneID
        try await app.waitUntil("shell") { app.foregroundPID(of: pane) != nil }
        app.sendText("printf 'HUI_NEEDLE_%s\\n' a b c\n")
        try await app.waitUntil("output") { (app.focusedView.readScreenText() ?? "").contains("HUI_NEEDLE_c") }
        #expect(app.press(KeyEvents.defaultPrefix))
        #expect(app.press(KeyEvents.down("[", keyCode: KeyEvents.keyCodeBracketLeft)))
    }

    private func screenLine(_ app: AppHarness, _ row: Int) -> String {
        let lines = (app.focusedView.readScreenText() ?? "").split(separator: "\n", omittingEmptySubsequences: false)
        return row < lines.count ? String(lines[row]) : ""
    }

    @Test func slashOpensSearchBarAndEnterJumpsToMatch() async throws {
        let app = try await AppHarness.make()
        defer { app.tearDown() }
        try await enterCopyModeWithNeedleOutput(app)
        #expect(app.press(KeyEvents.down("/", keyCode: KeyEvents.keyCodeSlash)))
        let bar = try #require(app.focusedView.searchBar)
        try await app.waitUntil("field focused") {
            ((bar.window?.firstResponder as? NSView)?.isDescendant(of: bar)) == true
        }
        #expect(app.session.copyModePane != nil)
        app.focusedView.searchState?.needle = "HUI_NEEDLE_b"
        app.focusedView.navigateSearch(.next)
        let cell = try #require(app.focusedView.copyCursorCell)
        #expect(cell.column == 0)
        #expect(screenLine(app, cell.row).hasPrefix("HUI_NEEDLE_b"))
        #expect(bar.window?.firstResponder === app.focusedView)
        #expect(app.press(KeyEvents.down("q", keyCode: KeyEvents.keyCodeQ)))
        #expect(app.focusedView.searchBar == nil)
        #expect(app.session.copyModePane == nil)
    }

    @Test func questionMarkSearchesBackwardAndNNavigates() async throws {
        let app = try await AppHarness.make()
        defer { app.tearDown() }
        try await enterCopyModeWithNeedleOutput(app)
        #expect(app.press(KeyEvents.down("?", ignoringModifiers: "?", keyCode: KeyEvents.keyCodeSlash, flags: .shift)))
        app.focusedView.searchState?.needle = "HUI_NEEDLE_"
        app.focusedView.navigateSearch(.next)
        let c = try #require(app.focusedView.copyCursorCell)
        #expect(screenLine(app, c.row).hasPrefix("HUI_NEEDLE_c"))
        #expect(app.press(KeyEvents.down("n", keyCode: KeyEvents.keyCodeN)))
        let b = try #require(app.focusedView.copyCursorCell)
        #expect(b.row == c.row - 1 && screenLine(app, b.row).hasPrefix("HUI_NEEDLE_b"))
        #expect(app.press(KeyEvents.down("N", ignoringModifiers: "n", keyCode: KeyEvents.keyCodeN, flags: .shift)))
        #expect(app.focusedView.copyCursorCell?.row == c.row)
        app.session.endCopyMode()
    }

    @Test func nWithoutNeedleDoesNothing() async throws {
        let app = try await AppHarness.make()
        defer { app.tearDown() }
        try await enterCopyModeWithNeedleOutput(app)
        let before = try #require(app.focusedView.copyCursorCell)
        #expect(app.press(KeyEvents.down("n", keyCode: KeyEvents.keyCodeN)))
        #expect(
            app.focusedView.copyCursorCell?.row == before.row && app.focusedView.copyCursorCell?.column == before.column
        )
        #expect(app.focusedView.searchBar == nil)
        app.session.endCopyMode()
    }
}
