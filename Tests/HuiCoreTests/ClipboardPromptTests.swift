import Testing

@testable import HuiCore

@Suite struct ClipboardPromptTests {
    @Test func pasteCopy() {
        let p = ClipboardPrompt.paste
        #expect(p.message == "Paste text containing newlines?")
        #expect(
            p.explanation
                == "The text contains newlines, so the shell may run part of it as commands. The text to paste is shown below."
        )
        #expect(p.confirmButtonTitle == "Paste")
        #expect(p.cancelButtonTitle == "Cancel")
    }

    @Test func readCopy() {
        let p = ClipboardPrompt.read
        #expect(p.message == "Allow the program to read the clipboard?")
        #expect(
            p.explanation
                == "A program in this terminal is attempting to read the clipboard. The current clipboard contents are shown below."
        )
        #expect(p.confirmButtonTitle == "Allow")
        #expect(p.cancelButtonTitle == "Deny")
    }

    @Test func writeCopy() {
        let p = ClipboardPrompt.write
        #expect(p.message == "Allow the program to write to the clipboard?")
        #expect(
            p.explanation
                == "A program in this terminal is attempting to write to the clipboard. The content to write is shown below."
        )
        #expect(p.confirmButtonTitle == "Allow")
        #expect(p.cancelButtonTitle == "Deny")
    }

    @Test func previewShowsFirstText() {
        let contents = [
            ClipboardContentSummary(mime: "image/png", byteCount: 3, text: nil),
            ClipboardContentSummary(mime: "text/plain", byteCount: 5, text: "hello"),
            ClipboardContentSummary(mime: "text/plain;charset=utf-8", byteCount: 5, text: "other"),
        ]
        #expect(ClipboardPrompt.preview(contents) == "hello")
    }

    @Test func previewTruncatesLongTextWithEllipsis() {
        let long = String(repeating: "あ", count: 1001)
        let shown = ClipboardPrompt.preview([.init(mime: "text/plain", byteCount: long.utf8.count, text: long)])
        #expect(shown == String(repeating: "あ", count: 1000) + "…")
        let exact = String(repeating: "a", count: 1000)
        #expect(ClipboardPrompt.preview([.init(mime: "text/plain", byteCount: 1000, text: exact)]) == exact)
    }

    @Test func previewListsNonTextMimes() {
        let contents = [
            ClipboardContentSummary(mime: "image/png", byteCount: 1234, text: nil),
            ClipboardContentSummary(mime: "text/html", byteCount: 7, text: nil),
        ]
        #expect(ClipboardPrompt.preview(contents) == "image/png (1234 bytes)\ntext/html (7 bytes)")
    }

    @Test func previewOfEmptyContentsIsPlaceholder() {
        #expect(ClipboardPrompt.preview([]) == "(empty)")
        #expect(ClipboardPrompt.preview([.init(mime: "text/plain", byteCount: 0, text: "")]) == "(empty)")
    }
}
