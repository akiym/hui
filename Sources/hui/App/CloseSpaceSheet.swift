import AppKit
import HuiCore

struct CloseSpaceAnswer {
    var choice: CloseSpaceChoice
    /// シートをキーで閉じたときのそのキー。押下はシートが受けたので、離しを端末に届けないために使う
    var dismissKeyCode: UInt16?
}

@MainActor
enum CloseSpaceSheet {
    /// Close Space を押したときだけ .close。Return・Escape・その他の応答は space を残す側に倒す
    static func run(_ prompt: CloseSpacePrompt, in window: NSWindow?) async -> CloseSpaceAnswer {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = prompt.message
        alert.informativeText = prompt.explanation
        alert.addButton(withTitle: CloseSpacePrompt.keepButtonTitle)
        alert.addButton(withTitle: CloseSpacePrompt.closeButtonTitle)
        // NSAlert は "Cancel" という題のボタンに Escape を割り当てる。既定ボタンは Return を持っていて Escape を足せないので、
        // 隠した Cancel で Escape を受けて keep に流す
        alert.addButton(withTitle: "Cancel").isHidden = true

        let response: NSApplication.ModalResponse
        let keyCode: UInt16?
        if let window {
            let result = await withCheckedContinuation {
                (continuation: CheckedContinuation<(NSApplication.ModalResponse, UInt16?), Never>) in
                alert.beginSheetModal(for: window) { response in
                    // 再開した Task からでは current event が次のイベントに移っているので、閉じたこの場で読む
                    let pressed = MainActor.assumeIsolated { NSApp.pressedKeyCode }
                    continuation.resume(returning: (response, pressed))
                }
            }
            response = result.0
            keyCode = result.1
        } else {
            response = alert.runModal()
            keyCode = NSApp.pressedKeyCode
        }
        return CloseSpaceAnswer(choice: response == .alertSecondButtonReturn ? .close : .keep, dismissKeyCode: keyCode)
    }
}
