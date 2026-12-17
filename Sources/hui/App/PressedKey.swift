import AppKit

extension NSApplication {
    /// 処理中のイベントがキーの押下ならその keyCode。押下を受けて閉じる・移る側が、離しを端末に届けないために読む
    var pressedKeyCode: UInt16? {
        guard let event = currentEvent, event.type == .keyDown else { return nil }
        return event.keyCode
    }
}
