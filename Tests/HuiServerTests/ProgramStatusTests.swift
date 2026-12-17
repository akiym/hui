import Foundation
import Testing

@testable import HuiServer

private func report(_ state: String, app: String? = "claude-code", msg: String? = nil) -> ProgramStatusReport {
    ProgramStatusReport(state: state, id: nil, kind: nil, progress: nil, app: app, title: nil, msg: msg)
}

@Suite struct ProgramStatusTests {
    @Test func firstReportStartsNow() {
        #expect(
            ProgramStatus.applying(report("working"), to: nil, now: 100)
                == ProgramStatus(state: "working", app: "claude-code", since: 100))
    }

    @Test func sameStateKeepsSinceButReplacesTheRest() {
        let old = ProgramStatus(state: "working", app: "claude-code", msg: "a", since: 100)
        #expect(
            ProgramStatus.applying(report("working", msg: nil), to: old, now: 200)
                == ProgramStatus(state: "working", app: "claude-code", since: 100))
    }

    @Test func newStateRestartsSince() {
        let old = ProgramStatus(state: "working", since: 100)
        #expect(ProgramStatus.applying(report("blocked"), to: old, now: 200)?.since == 200)
    }

    @Test func doneAndIdleShareSince() {
        let old = ProgramStatus(state: "done", since: 100)
        #expect(ProgramStatus.applying(report("idle"), to: old, now: 200)?.since == 100)
        #expect(
            ProgramStatus.applying(report("done"), to: ProgramStatus(state: "idle", since: 100), now: 200)?.since == 100
        )
    }

    @Test func clearRemovesTheRecord() {
        #expect(ProgramStatus.applying(report("clear"), to: ProgramStatus(state: "idle", since: 1), now: 2) == nil)
    }
}
