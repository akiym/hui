import Foundation
import Testing

@testable import HuiCore

@Suite struct FinishedCommandTests {
    private let at = Date(timeIntervalSince1970: 1000)

    @Test func rowlessPaneGetsADoneRow() {
        let row = FinishedCommand.doneRow(
            replacing: nil, title: "make failed (exit 2)", failed: true, at: at)
        #expect(row?.kind == .other)
        #expect(row?.state == .done)
        #expect(row?.app == nil)
        #expect(row?.since == at)
        #expect(row?.summary == "make failed (exit 2)")
        #expect(row?.failed == true)
    }

    @Test func watchedRowIsReplaced() {
        let current = AgentInfo(kind: .other, state: .working, app: "make")
        let row = FinishedCommand.doneRow(
            replacing: current, title: "make finished", failed: false, at: at)
        #expect(row?.state == .done)
        #expect(row?.app == "make")
        #expect(row?.failed == false)
    }

    @Test func unreadFinishedRowIsReplacedByTheNewerNotice() {
        let current = AgentInfo(kind: .other, state: .done, since: at, summary: "make finished", failed: false)
        let row = FinishedCommand.doneRow(
            replacing: current, title: "make failed (exit 2)", failed: true, at: at)
        #expect(row?.failed == true)
        #expect(row?.summary == "make failed (exit 2)")
    }

    @Test func summarylessOtherDoneIsLeftAlone() {
        let current = AgentInfo(kind: .other, state: .done)
        #expect(FinishedCommand.doneRow(replacing: current, title: "t", failed: false, at: at) == nil)
    }

    @Test func agentRowIsLeftAlone() {
        let claude = AgentInfo(kind: .claude, state: .working)
        #expect(FinishedCommand.doneRow(replacing: claude, title: "t", failed: false, at: at) == nil)
        let blocked = AgentInfo(kind: .other, state: .blocked)
        #expect(FinishedCommand.doneRow(replacing: blocked, title: "t", failed: false, at: at) == nil)
    }

    @Test func labelPrefersSummary() {
        let done = AgentInfo(kind: .other, state: .done, summary: "make finished")
        #expect(done.label(paneTitle: "~/src") == "make finished")
        let claude = AgentInfo(kind: .claude, state: .working)
        #expect(claude.label(paneTitle: "✳ Fix it") == TerminalTitle.sessionName("✳ Fix it", kind: .claude))
    }
}
