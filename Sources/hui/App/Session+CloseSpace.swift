import Foundation
import HuiCore

extension Session {
    enum CloseSpaceRequest {
        case pane(PaneID)
        case tab(TabID)
    }

    func enqueueCloseSpace(_ request: CloseSpaceRequest) {
        closeSpaceQueue.append(request)
        guard !closeSpacePromptActive else { return }
        closeSpacePromptActive = true
        // キー処理や libghostty の callback から抜けてから尋ねる
        Task { @MainActor in await self.drainCloseSpaceQueue() }
    }

    /// 確認は 1 つずつ。尋ねている間に状態が変わりうるので、尋ねる前と答えが返った後の両方で要求を見直す
    private func drainCloseSpaceQueue() async {
        while !closeSpaceQueue.isEmpty {
            let request = closeSpaceQueue.removeFirst()
            guard closeSpaceTargetExists(request) else { continue }
            guard let wsID = workspaceEmptied(by: request),
                let ws = state.workspace(wsID)
            else {
                closeSpaceTarget(request, keepingWorkspace: false)
                continue
            }
            let returnTo = state.activeWorkspaceID
            // どの space を消すかを名前だけで判断させず、画面に出ている space について尋ねる
            if wsID != returnTo {
                selectWorkspace(wsID)
            }
            // シートの前に押した prefix が残ると、シートを閉じた後の最初のキーが prefix 付きの操作に化ける
            keyRouter?.cancelPrefix()
            let prompt = CloseSpacePrompt(spaceName: name(of: ws), cwd: ws.cwd, home: NSHomeDirectory())
            let answer: CloseSpaceAnswer
            if let askCloseSpace {
                answer = await askCloseSpace(prompt)
            } else {
                answer = CloseSpaceAnswer(choice: .close)
            }
            settleCloseSpace(request, choice: answer.choice, returningTo: returnTo)
            if let keyCode = answer.dismissKeyCode {
                // フォーカスを動かし終えてから入れる。resignFirstResponder が集合を空にするので
                surfaceView(for: state.activeTab.focusedPaneID)?.swallowNextKeyUp(keyCode: keyCode)
            }
        }
        closeSpacePromptActive = false
    }

    /// 答えが返るまでに状態が変わっていれば、その時点の状態に合わせて閉じ方を決め直す
    private func settleCloseSpace(
        _ request: CloseSpaceRequest, choice: CloseSpaceChoice, returningTo returnTo: WorkspaceID
    ) {
        guard closeSpaceTargetExists(request) else { return }
        guard workspaceEmptied(by: request) != nil else {
            closeSpaceTarget(request, keepingWorkspace: false)
            return
        }
        closeSpaceTarget(request, keepingWorkspace: choice == .keep)
        // keep なら残した space に居続ける。close なら尋ねるために切り替える前の space に戻す
        if choice == .close, returnTo != state.activeWorkspaceID,
            state.workspaces.contains(where: { $0.id == returnTo })
        {
            selectWorkspace(returnTo)
        }
    }

    private func closeSpaceTargetExists(_ request: CloseSpaceRequest) -> Bool {
        switch request {
        case .pane(let pane): return state.panes[pane] != nil
        case .tab(let tab): return state.tab(tab) != nil
        }
    }

    private func workspaceEmptied(by request: CloseSpaceRequest) -> WorkspaceID? {
        switch request {
        case .pane(let pane): return state.workspaceEmptied(byClosingPane: pane)
        case .tab(let tab): return state.workspaceEmptied(byClosingTab: tab)
        }
    }
}
