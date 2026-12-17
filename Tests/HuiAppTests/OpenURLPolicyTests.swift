import Foundation
import GhosttyKit
import Testing

@testable import hui

@Suite struct OpenURLPolicyTests {
    @Test func textWithSchemeOpensAsIs() {
        #expect(
            GhosttyApp.urlToOpen(kind: GHOSTTY_ACTION_OPEN_URL_KIND_TEXT, string: "https://example.test/a?b=1")
                == URL(string: "https://example.test/a?b=1"))
    }

    @Test func textWithoutSchemeOpensAsFile() {
        #expect(
            GhosttyApp.urlToOpen(kind: GHOSTTY_ACTION_OPEN_URL_KIND_TEXT, string: "/usr/bin/../lib/x.txt")
                == URL(fileURLWithPath: "/usr/lib/x.txt"))
    }

    @Test func htmlIsTreatedLikeText() {
        #expect(
            GhosttyApp.urlToOpen(kind: GHOSTTY_ACTION_OPEN_URL_KIND_HTML, string: "mailto:a@example.test")
                == URL(string: "mailto:a@example.test"))
    }

    @Test(arguments: ["http://example.test", "https://example.test/x", "mailto:a@example.test", "HTTPS://example.test"])
    func osc8AllowsWebAndMail(_ string: String) {
        #expect(GhosttyApp.urlToOpen(kind: GHOSTTY_ACTION_OPEN_URL_KIND_OSC8, string: string) == URL(string: string))
    }

    @Test(arguments: [
        "file:///etc/passwd", "x-apple.systempreferences:com.apple.preference.security", "/tmp/x", "not a url", "",
    ])
    func osc8RefusesOtherSchemes(_ string: String) {
        #expect(GhosttyApp.urlToOpen(kind: GHOSTTY_ACTION_OPEN_URL_KIND_OSC8, string: string) == nil)
    }

    @Test func unknownKindIsAsStrictAsOSC8() {
        #expect(GhosttyApp.urlToOpen(kind: GHOSTTY_ACTION_OPEN_URL_KIND_UNKNOWN, string: "file:///tmp/x") == nil)
        #expect(
            GhosttyApp.urlToOpen(kind: GHOSTTY_ACTION_OPEN_URL_KIND_UNKNOWN, string: "https://example.test")
                == URL(string: "https://example.test"))
    }
}
