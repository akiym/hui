import Testing

@testable import HuiCore

@Suite struct ClipboardMimeTests {
    @Test func acceptsLibghosttyTextMimes() {
        for mime in ["text/plain", "text/plain;charset=utf-8", "UTF8_STRING", "TEXT", "STRING"] {
            #expect(ClipboardMime.isText(mime), "\(mime)")
        }
    }

    @Test func rejectsPrefixOnlyAndOtherMimes() {
        for mime in ["text/plainX", "text/plain; charset=utf-8", "text/html", "image/png", "utf8_string", ""] {
            #expect(!ClipboardMime.isText(mime), "\(mime)")
        }
    }
}
