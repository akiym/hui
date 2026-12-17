import Testing

@testable import HuiDaemon

@Test func finishingAWatchedCommandReportsItOnce() {
    var w = CommandWatch()
    #expect(w.apply(.commandStart) == nil)
    #expect(w.arm(name: "make") == .armed)
    #expect(w.arm(name: "other") == .alreadyArmed)
    #expect(w.apply(.commandEnd(exitCode: 2)) == FinishedCommand(name: "make", exitCode: 2))
    #expect(!w.isWatching && !w.running)
    #expect(w.apply(.commandEnd(exitCode: 0)) == nil)
}

@Test func armingWithNothingRunningIsRefused() {
    var w = CommandWatch()
    #expect(w.arm(name: "zsh") == .refused("no command is running"))
    _ = w.apply(.commandStart)
    _ = w.apply(.commandEnd(exitCode: 0))
    #expect(w.arm(name: "zsh") == .refused("no command is running"))
    #expect(!w.isWatching)
}

@Test func endWithoutExitCodeReportsNil() {
    var w = CommandWatch()
    _ = w.apply(.commandStart)
    _ = w.arm(name: nil)
    #expect(w.apply(.commandEnd(exitCode: nil)) == FinishedCommand(name: nil, exitCode: nil))
}

@Test func typeAheadDoesNotCarryTheWatchToTheNextCommand() {
    var w = CommandWatch()
    _ = w.apply(.commandStart)
    _ = w.arm(name: "make")
    let finished = [ShellEvent.commandEnd(exitCode: 0), .commandStart, .commandEnd(exitCode: 1)].compactMap {
        w.apply($0)
    }
    #expect(finished == [FinishedCommand(name: "make", exitCode: 0)])
}

@Test func disarmStopsTheWatch() {
    var w = CommandWatch()
    _ = w.apply(.commandStart)
    _ = w.arm(name: "make")
    let first = w.disarm()
    let second = w.disarm()
    #expect(first)
    #expect(!second)
    #expect(w.apply(.commandEnd(exitCode: 0)) == nil)
}
