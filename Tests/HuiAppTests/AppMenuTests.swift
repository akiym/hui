import AppKit
import HuiCore
import Testing

@testable import hui

@MainActor
struct AppMenuTests {
    @Test func appMenuStartsWithAbout() throws {
        _ = NSApplication.shared
        let menu = AppDelegate().makeMainMenu()
        let appMenu = try #require(menu.items.first?.submenu)
        #expect(appMenu.items.first?.title == "About hui")
        #expect(appMenu.items.first?.action == #selector(AppDelegate.showAbout(_:)))
    }

    @Test func aboutPanelShowsHuiAndGhosttyVersions() throws {
        let options = AppDelegate.aboutPanelOptions
        #expect(options[.applicationName] as? String == "hui")
        #expect(options[.applicationVersion] as? String == Hui.version)
        #expect(options[.version] as? String == "")
        let credits = try #require(options[.credits] as? NSAttributedString)
        #expect(credits.string.hasPrefix("libghostty "))
        #expect(credits.string.count > "libghostty ".count)
    }
}
