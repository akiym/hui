import Testing

@testable import HuiCore

extension AgentTracker {
    /// 止まった報告を入れ、猶予が過ぎたことにする
    fileprivate mutating func finish(app: String? = nil, focused: Bool = false) -> AgentTransition? {
        _ = apply(.idle, app: app, paneIsVisibleAndFocused: focused)
        return settle(paneIsVisibleAndFocused: focused)
    }
}

@Suite struct AgentTrackerTests {
    @Test func workingToIdleBecomesDoneWhenNotFocused() {
        var t = AgentTracker()
        #expect(t.apply(.working, paneIsVisibleAndFocused: false) == nil)
        #expect(t.state == .working)
        #expect(t.apply(.idle, paneIsVisibleAndFocused: false) == nil)
        #expect(t.isSettling)
        #expect(t.state == .working)
        #expect(t.settle(paneIsVisibleAndFocused: false) == .done)
        #expect(!t.isSettling)
        #expect(t.state == .done)
    }

    @Test func workingToIdleStaysIdleWhenFocused() {
        var t = AgentTracker()
        _ = t.apply(.working, paneIsVisibleAndFocused: true)
        #expect(t.finish(focused: true) == .done)
        #expect(t.state == .idle)
    }

    @Test func workingAgainWhileSettlingIsNotADone() {
        var t = AgentTracker()
        _ = t.apply(.working, paneIsVisibleAndFocused: false)
        _ = t.apply(.idle, paneIsVisibleAndFocused: false)
        #expect(t.apply(.working, paneIsVisibleAndFocused: false) == nil)
        #expect(!t.isSettling)
        #expect(t.settle(paneIsVisibleAndFocused: false) == nil)
        #expect(t.state == .working)
    }

    @Test func repeatedIdleWhileSettlingKeepsSettling() {
        var t = AgentTracker()
        _ = t.apply(.working, paneIsVisibleAndFocused: false)
        _ = t.apply(.idle, paneIsVisibleAndFocused: false)
        #expect(t.apply(.idle, paneIsVisibleAndFocused: false) == nil)
        #expect(t.isSettling)
        #expect(t.settle(paneIsVisibleAndFocused: false) == .done)
    }

    @Test func blockedWhileSettlingRequestsWithoutADone() {
        var t = AgentTracker()
        _ = t.apply(.working, paneIsVisibleAndFocused: false)
        _ = t.apply(.idle, paneIsVisibleAndFocused: false)
        #expect(t.apply(.blocked, paneIsVisibleAndFocused: false) == .request)
        #expect(t.settle(paneIsVisibleAndFocused: false) == nil)
        #expect(t.state == .blocked)
    }

    @Test func appChangeWhileSettlingStartsOver() {
        var t = AgentTracker()
        _ = t.apply(.working, app: "sbx", paneIsVisibleAndFocused: false)
        _ = t.apply(.idle, app: "sbx", paneIsVisibleAndFocused: false)
        #expect(t.apply(.idle, app: "claude", paneIsVisibleAndFocused: false) == nil)
        #expect(t.settle(paneIsVisibleAndFocused: false) == nil)
        #expect(t.state == .idle)
    }

    @Test func settleWithoutAStopDoesNothing() {
        var t = AgentTracker()
        #expect(t.settle(paneIsVisibleAndFocused: false) == nil)
        #expect(t.state == .unknown)
    }

    @Test func blockedFiresRequestOnce() {
        var t = AgentTracker()
        #expect(t.apply(.blocked, paneIsVisibleAndFocused: false) == .request)
        #expect(t.state == .blocked)
        #expect(t.apply(.blocked, paneIsVisibleAndFocused: false) == nil)
        #expect(t.apply(.idle, paneIsVisibleAndFocused: false) == nil)
        #expect(t.state == .idle)
        #expect(t.apply(.blocked, paneIsVisibleAndFocused: false) == .request)
    }

    @Test func doneStaysUntilSeen() {
        var t = AgentTracker()
        _ = t.apply(.working, paneIsVisibleAndFocused: false)
        _ = t.finish()
        #expect(t.apply(.idle, paneIsVisibleAndFocused: false) == nil)
        #expect(t.state == .done)
        t.markSeen()
        #expect(t.state == .idle)
        t.markSeen()
        #expect(t.state == .idle)
    }

    @Test func markSeenKeepsNonDoneStates() {
        var t = AgentTracker()
        _ = t.apply(.working, paneIsVisibleAndFocused: false)
        t.markSeen()
        #expect(t.state == .working)
    }

    @Test func unknownKeepsState() {
        var t = AgentTracker()
        _ = t.apply(.working, paneIsVisibleAndFocused: false)
        #expect(t.apply(.unknown, paneIsVisibleAndFocused: false) == nil)
        #expect(t.state == .working)
    }

    @Test func doneReturnsToWorkingAndFiresDoneAgain() {
        var t = AgentTracker()
        _ = t.apply(.working, paneIsVisibleAndFocused: false)
        #expect(t.finish() == .done)
        #expect(t.apply(.working, paneIsVisibleAndFocused: false) == nil)
        #expect(t.state == .working)
        #expect(t.finish() == .done)
        #expect(t.state == .done)
    }

    @Test func doneBecomesBlockedWithRequest() {
        var t = AgentTracker()
        _ = t.apply(.working, paneIsVisibleAndFocused: false)
        _ = t.finish()
        #expect(t.apply(.blocked, paneIsVisibleAndFocused: false) == .request)
        #expect(t.state == .blocked)
    }

    @Test func doneIsKeptEvenWhenPaneBecomesFocusedWithoutMarkSeen() {
        // フォーカスが当たっただけでは消えず、markSeen で初めて idle に戻る
        var t = AgentTracker()
        _ = t.apply(.working, paneIsVisibleAndFocused: false)
        _ = t.finish()
        #expect(t.apply(.idle, paneIsVisibleAndFocused: true) == nil)
        #expect(t.state == .done)
        t.markSeen()
        #expect(t.state == .idle)
    }

    @Test func idleFromUnknownDoesNotFireDone() {
        var t = AgentTracker()
        #expect(t.apply(.idle, paneIsVisibleAndFocused: false) == nil)
        #expect(t.state == .idle)
    }

    @Test func programStatusStatesMapToAgentStates() {
        #expect(AgentState(programStatus: "working") == .working)
        #expect(AgentState(programStatus: "blocked") == .blocked)
        #expect(AgentState(programStatus: "error") == .blocked)
        #expect(AgentState(programStatus: "idle") == .idle)
        #expect(AgentState(programStatus: "done") == .idle)
        #expect(AgentState(programStatus: "clear") == nil)
    }
}

@Suite struct AgentTrackerErrorTests {
    @Test func errorRequestsAndStaysUntilSeen() {
        var t = AgentTracker()
        _ = t.apply(.working, paneIsVisibleAndFocused: false)
        #expect(t.apply(.blocked, isError: true, paneIsVisibleAndFocused: false) == .request)
        #expect(t.state == .blocked)
        #expect(t.apply(.blocked, isError: true, paneIsVisibleAndFocused: false) == nil)
        #expect(t.state == .blocked)
        t.markSeen()
        #expect(t.state == .idle)
    }

    @Test func seenErrorIsNotRaisedAgainByTheSameReport() {
        var t = AgentTracker()
        _ = t.apply(.blocked, isError: true, paneIsVisibleAndFocused: false)
        t.markSeen()
        #expect(t.apply(.blocked, isError: true, paneIsVisibleAndFocused: false) == nil)
        #expect(t.state == .idle)
    }

    @Test func errorAfterAnotherStateIsRaisedAgain() {
        var t = AgentTracker()
        _ = t.apply(.blocked, isError: true, paneIsVisibleAndFocused: false)
        t.markSeen()
        _ = t.apply(.working, paneIsVisibleAndFocused: false)
        #expect(t.apply(.blocked, isError: true, paneIsVisibleAndFocused: false) == .request)
        #expect(t.state == .blocked)
    }

    @Test func errorWhileWatchingRequestsButStaysIdle() {
        var t = AgentTracker()
        _ = t.apply(.working, paneIsVisibleAndFocused: true)
        #expect(t.apply(.blocked, isError: true, paneIsVisibleAndFocused: true) == .request)
        #expect(t.state == .idle)
        #expect(t.apply(.blocked, isError: true, paneIsVisibleAndFocused: false) == nil)
        #expect(t.state == .idle)
    }

    @Test func markSeenKeepsABlockedThatWaitsForAnAnswer() {
        var t = AgentTracker()
        _ = t.apply(.blocked, paneIsVisibleAndFocused: false)
        t.markSeen()
        #expect(t.state == .blocked)
    }

    @Test func blockedAfterASeenErrorRequests() {
        var t = AgentTracker()
        _ = t.apply(.blocked, isError: true, paneIsVisibleAndFocused: false)
        t.markSeen()
        #expect(t.apply(.blocked, paneIsVisibleAndFocused: false) == .request)
        t.markSeen()
        #expect(t.state == .blocked)
    }

    @Test func blockedReplacingAnUnseenErrorIsNoLongerDismissedBySeeing() {
        var t = AgentTracker()
        _ = t.apply(.blocked, isError: true, paneIsVisibleAndFocused: false)
        #expect(t.apply(.blocked, paneIsVisibleAndFocused: false) == nil)
        t.markSeen()
        #expect(t.state == .blocked)
    }
}

@Suite struct AgentTrackerAppTests {
    @Test func appChangeStartsOver() {
        var t = AgentTracker()
        _ = t.apply(.working, app: "sbx", paneIsVisibleAndFocused: false)
        #expect(t.apply(.idle, app: "claude", paneIsVisibleAndFocused: false) == nil)
        #expect(t.state == .idle)
    }

    @Test func sameAppStillFinishes() {
        var t = AgentTracker()
        _ = t.apply(.working, app: "claude", paneIsVisibleAndFocused: false)
        #expect(t.finish(app: "claude") == .done)
        #expect(t.state == .done)
    }

    @Test func missingAppDoesNotStartOver() {
        var t = AgentTracker()
        _ = t.apply(.working, app: "claude", paneIsVisibleAndFocused: false)
        #expect(t.finish(app: nil) == .done)
        var u = AgentTracker()
        _ = u.apply(.working, app: nil, paneIsVisibleAndFocused: false)
        #expect(u.finish(app: "claude") == .done)
    }

    @Test func appChangeWhileBlockedStillRequests() {
        var t = AgentTracker()
        #expect(t.apply(.blocked, app: "a", paneIsVisibleAndFocused: false) == .request)
        #expect(t.apply(.blocked, app: "b", paneIsVisibleAndFocused: false) == .request)
    }
}
