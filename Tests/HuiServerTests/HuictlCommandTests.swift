import Foundation
import Testing

@testable import HuiServer

struct HuictlCommandTests {
    @Test func notifyParsesWordsAndOptions() throws {
        let id = UUID()
        let cmd = try HuictlCommand.parse([
            "notify", "-t", "deploy", "-s", "staging", "--no-sound", "--pane", id.uuidString, "went", "up",
        ])
        guard case .notify(let o) = cmd else {
            Issue.record("not notify")
            return
        }
        #expect(o.title == "deploy" && o.subtitle == "staging" && !o.sound && o.pane == .pane(id))
        #expect(o.words == ["went", "up"] && o.command == nil && o.message == nil && !o.messageFromStdin)
    }

    @Test func notifyParsesCommandAfterDashDash() throws {
        guard case .notify(let o) = try HuictlCommand.parse(["notify", "--", "make", "-j", "test"]) else {
            Issue.record("not notify")
            return
        }
        #expect(o.command == ["make", "-j", "test"] && o.words.isEmpty && o.pane == .environment && o.sound)
    }

    @Test func notifyMessageDashMeansStdin() throws {
        guard case .notify(let o) = try HuictlCommand.parse(["notify", "-m", "-"]) else {
            Issue.record("not notify")
            return
        }
        #expect(o.messageFromStdin && o.message == nil)
        guard case .notify(let none) = try HuictlCommand.parse(["notify", "--pane", "none", "hi"]) else {
            Issue.record("not notify")
            return
        }
        #expect(none.pane == .none)
    }

    @Test func notifyRejectsBadShapes() {
        for args in [
            ["notify", "--"], ["notify", "a", "--", "b"], ["notify", "-m", "-", "--", "b"], ["notify", "--pane", "x"],
            ["notify", "--bogus"], ["bogus"], [],
        ] {
            #expect(throws: HuictlUsageError.self, "\(args)") { try HuictlCommand.parse(args) }
        }
    }

    @Test func helpWins() throws {
        #expect(try HuictlCommand.parse(["--help"]) == .help)
        #expect(try HuictlCommand.parse(["notify", "-h"]) == .help)
        #expect(try HuictlCommand.parse(["help"]) == .help)
        #expect(HuictlCommand.usage.hasPrefix("usage: huictl notify"))
    }

    @Test func bareHelpWordOutsideTheFirstPositionIsData() throws {
        guard case .notify(let n) = try HuictlCommand.parse(["notify", "need", "help"]) else {
            Issue.record("not notify")
            return
        }
        #expect(n.words == ["need", "help"])
        guard case .status(let s) = try HuictlCommand.parse(["status", "working", "--title", "help"]) else {
            Issue.record("not status")
            return
        }
        #expect(s.title == "help")
    }

    @Test func helpFlagAfterDashDashBelongsToTheCommand() throws {
        guard case .notify(let o) = try HuictlCommand.parse(["notify", "--", "ls", "-h"]) else {
            Issue.record("not notify")
            return
        }
        #expect(o.command == ["ls", "-h"])
    }

    @Test func statusParsesEverything() throws {
        guard
            case .status(let o) = try HuictlCommand.parse([
                "status", "blocked", "--app", "make", "-m", "y/n?", "--title", "t", "--kind", "question", "--progress",
                "50",
            ])
        else {
            Issue.record("not status")
            return
        }
        #expect(
            o
                == StatusOptions(
                    state: "blocked", app: "make", message: "y/n?", messageFromStdin: false, title: "t",
                    kind: "question", progress: 50))
        guard case .status(let d) = try HuictlCommand.parse(["status", "working"]) else {
            Issue.record("not status")
            return
        }
        #expect(d.app == "script" && d.kind == nil && d.progress == nil)
    }

    @Test func statusRejectsValuesTheScannerWouldDrop() {
        for args in [
            ["status"], ["status", "busy"], ["status", "idle", "--kind", "auth"],
            ["status", "idle", "--progress", "3"],
            ["status", "working", "--progress", "101"], ["status", "working", "--app", "a/b"],
            ["status", "working", "--app", "a b"],
            ["status", "working", "--app", String(repeating: "x", count: 33)], ["status", "clear", "--app", "x"],
            ["status", "blocked", "--kind", "other"],
        ] {
            #expect(throws: HuictlUsageError.self, "\(args)") { try HuictlCommand.parse(args) }
        }
    }
}
