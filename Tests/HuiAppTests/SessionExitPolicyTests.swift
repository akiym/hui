import HuiServer
import Testing

@testable import hui

@Suite struct SessionExitPolicyTests {
    @Test func closesOnCleanExitOrAfterAbnormalRuntime() {
        #expect(Session.shouldClose(onExit: .exited(0), runtimeMilliseconds: 10))
        #expect(Session.shouldClose(onExit: .exited(127), runtimeMilliseconds: 251))
        #expect(!Session.shouldClose(onExit: .exited(127), runtimeMilliseconds: 250))
        #expect(Session.shouldClose(onExit: .signaled(1), runtimeMilliseconds: 5000))
        #expect(!Session.shouldClose(onExit: .signaled(9), runtimeMilliseconds: 100))
    }
}
