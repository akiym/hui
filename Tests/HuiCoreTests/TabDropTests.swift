import Testing

@testable import HuiCore

@Suite struct TabDropTests {
    private let active = TabID(), other = TabID(), third = TabID()

    @Test func stayingOnAnotherTabForTheDelaySwitches() {
        var s = SpringLoad()
        #expect(s.update(hover: .tab(other), activeTab: active, now: 10) == nil)
        #expect(s.update(hover: .tab(other), activeTab: active, now: 10.49) == nil)
        #expect(s.update(hover: .tab(other), activeTab: active, now: 10.5) == other)
        // 切り替えた後は待ちが消える(同じ時刻に呼び直しても二度は返さない)
        #expect(s.update(hover: .tab(other), activeTab: active, now: 10.5) == nil)
        #expect(s.update(hover: .tab(other), activeTab: other, now: 11.5) == nil)
    }

    @Test func movingToAnotherTabRestartsTheWait() {
        var s = SpringLoad()
        #expect(s.update(hover: .tab(other), activeTab: active, now: 0) == nil)
        #expect(s.update(hover: .tab(third), activeTab: active, now: 0.3) == nil)
        #expect(s.update(hover: .tab(third), activeTab: active, now: 0.5) == nil)
        #expect(s.update(hover: .tab(third), activeTab: active, now: 0.8) == third)
    }

    @Test func leavingTheTabClearsTheWait() {
        var s = SpringLoad()
        #expect(s.update(hover: .tab(other), activeTab: active, now: 0) == nil)
        #expect(s.update(hover: nil, activeTab: active, now: 0.2) == nil)
        #expect(s.pendingTab == nil)
        #expect(s.update(hover: .tab(other), activeTab: active, now: 0.6) == nil)
        #expect(s.update(hover: .tab(other), activeTab: active, now: 1.1) == other)
    }

    @Test func activeTabAndNewTabNeverSwitch() {
        var s = SpringLoad()
        #expect(s.update(hover: .tab(active), activeTab: active, now: 0) == nil)
        #expect(s.pendingTab == nil)
        #expect(s.update(hover: .newTab, activeTab: active, now: 0) == nil)
        #expect(s.pendingTab == nil)
        #expect(s.update(hover: .tab(active), activeTab: active, now: 5) == nil)
    }
}
