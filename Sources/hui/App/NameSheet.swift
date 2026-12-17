import AppKit

@MainActor
enum NameSheet {
    /// キャンセルまたは空文字のときは nil を返す。
    static func run(in window: NSWindow, title: String, initial: String) async -> String? {
        let alert = NSAlert()
        alert.messageText = title
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Cancel")
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        field.stringValue = initial
        alert.accessoryView = field
        alert.window.initialFirstResponder = field

        let response = await withCheckedContinuation {
            (continuation: CheckedContinuation<NSApplication.ModalResponse, Never>) in
            alert.beginSheetModal(for: window) { response in
                continuation.resume(returning: response)
            }
        }
        guard response == .alertFirstButtonReturn else { return nil }
        let name = field.stringValue
        return name.isEmpty ? nil : name
    }
}
