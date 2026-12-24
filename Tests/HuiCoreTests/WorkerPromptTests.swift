import Testing

@testable import HuiCore

struct WorkerPromptTests {
    @Test func hiddenCharactersAreSpelledOut() {
        #expect(
            VisibleText.escaping("a\u{202E}b\u{200B}c\u{1B}[2J", multiline: false) == "a<U+202E>b<U+200B>c<U+001B>[2J")
        // タグ文字は見えないまま agent には読める
        #expect(VisibleText.escaping("ok\u{E0041}", multiline: true) == "ok<U+E0041>")
        #expect(VisibleText.escaping("1\n\t2\r\n3", multiline: true) == "1\n\t2<U+000D>\n3")
        #expect(VisibleText.escaping("1\n2", multiline: false) == "1<U+000A>2")
    }

    @Test func ordinaryTextIsUnchanged() {
        let text = "ログインを直す — «fix» ✔️ 漢字 é e\u{301} 👍"
        #expect(VisibleText.escaping(text, multiline: false) == text)
    }

    @Test func rowsSayWhereAndHowItRuns() {
        var prompt = WorkerPrompt(
            requester: "api", directory: "/Users/x/src/web", agent: "claude", title: "Fix\u{202E}", worktree: nil,
            newSandbox: false, prompt: "one", home: "/Users/x")
        #expect(prompt.message == "\"api\" wants to start a worker")
        #expect(prompt.rows.map(\.label) == ["Title", "Directory", "Agent", "Sandbox"])
        #expect(
            prompt.rows.map(\.value) == [
                "Fix<U+202E>", "~/src/web", "claude (sbxwrap)", "Uses the existing sandbox",
            ])
        #expect(prompt.promptHeading == "Prompt")
        prompt.worktree = "feat/x"
        prompt.newSandbox = true
        prompt.prompt = "one\n\n\n\nfive"
        #expect(prompt.rows.suffix(2).map(\.value) == ["feat/x", "Creates a new sandbox"])
        #expect(prompt.promptHeading == "Prompt (5 lines)")
    }

    @Test func workspaceOpensBelowTheRequesterWithoutMoving() throws {
        var state = SessionState(initialCwd: "/a")
        let requester = state.focusedPane.id
        let first = state.activeWorkspaceID
        let wrapped = state.wrapInDirectory(first, name: "group")
        let directory = try #require(wrapped)
        _ = state.newWorkspace(cwd: "/b")
        let last = state.activeWorkspaceID
        let elsewhere = state.newWorkspace(cwd: "/c")
        let active = state.activeWorkspaceID

        let made = state.openWorkspace(below: requester, cwd: "/web", name: "fix")
        let pane = try #require(made)
        let opened = try #require(state.workspace(containing: pane))
        #expect(opened.customName == "fix" && opened.cwd == "/web" && state.panes[pane]?.cwd == "/web")
        #expect(state.tree.parent(of: .space(opened.id)) == directory)
        #expect(state.workspaces.map(\.id) == [first, opened.id, last, active])
        #expect(state.workspaces.map(\.id) == state.tree.leaves)
        #expect(state.activeWorkspaceID == active && state.focusedPane.id == elsewhere)
        let orphan = state.openWorkspace(below: PaneID(), cwd: "/x", name: "x")
        #expect(orphan == nil)
    }
}
