import GhosttyKit
import HuiCore
import Testing

@testable import hui

@MainActor
@Suite struct ClipboardConfirmTests {
    @Test func pasteRequestIsPastePrompt() {
        #expect(Clipboard.prompt(for: GHOSTTY_CLIPBOARD_REQUEST_PASTE) == .paste)
    }

    @Test func readRequestsArePrompted() {
        #expect(Clipboard.prompt(for: GHOSTTY_CLIPBOARD_REQUEST_OSC_52_READ) == .read)
        #expect(Clipboard.prompt(for: GHOSTTY_CLIPBOARD_REQUEST_KITTY_READ) == .read)
    }

    @Test func writeRequestsArePrompted() {
        #expect(Clipboard.prompt(for: GHOSTTY_CLIPBOARD_REQUEST_OSC_52_WRITE) == .write)
        #expect(Clipboard.prompt(for: GHOSTTY_CLIPBOARD_REQUEST_KITTY_WRITE) == .write)
    }

    @Test func listAndUnknownRequestsAreNotPrompted() {
        #expect(Clipboard.prompt(for: GHOSTTY_CLIPBOARD_REQUEST_LIST) == nil)
        #expect(Clipboard.prompt(for: ghostty_clipboard_request_e(rawValue: 99)) == nil)
    }
}
