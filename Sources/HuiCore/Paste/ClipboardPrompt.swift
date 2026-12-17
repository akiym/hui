import Foundation

public struct ClipboardContentSummary: Equatable, Sendable {
    public var mime: String
    public var byteCount: Int
    /// MIME がテキスト(`ClipboardMime.isText`)のときの UTF-8 の中身。それ以外は nil
    public var text: String?

    public init(mime: String, byteCount: Int, text: String?) {
        self.mime = mime
        self.byteCount = byteCount
        self.text = text
    }
}

public enum ClipboardPrompt: Equatable, Sendable {
    case paste
    case read
    case write

    public static let previewLimit = 1000

    public var message: String {
        switch self {
        case .paste: "Paste text containing newlines?"
        case .read: "Allow the program to read the clipboard?"
        case .write: "Allow the program to write to the clipboard?"
        }
    }

    public var explanation: String {
        switch self {
        case .paste:
            "The text contains newlines, so the shell may run part of it as commands. The text to paste is shown below."
        case .read:
            "A program in this terminal is attempting to read the clipboard. The current clipboard contents are shown below."
        case .write:
            "A program in this terminal is attempting to write to the clipboard. The content to write is shown below."
        }
    }

    public var confirmButtonTitle: String {
        switch self {
        case .paste: "Paste"
        case .read, .write: "Allow"
        }
    }

    public var cancelButtonTitle: String {
        switch self {
        case .paste: "Cancel"
        case .read, .write: "Deny"
        }
    }

    public static func preview(_ contents: [ClipboardContentSummary]) -> String {
        if let text = contents.lazy.compactMap(\.text).first(where: { !$0.isEmpty }) {
            let head = text.prefix(previewLimit)
            return head.count < text.count ? String(head) + "…" : text
        }
        if contents.contains(where: { $0.text != nil }) || contents.isEmpty {
            return "(empty)"
        }
        return contents.map { "\($0.mime) (\($0.byteCount) bytes)" }.joined(separator: "\n")
    }
}
