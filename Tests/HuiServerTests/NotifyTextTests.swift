import Foundation
import Testing

@testable import HuiServer

struct NotifyTextTests {
    @Test func failedFollowsTheShellExitCode() {
        #expect(NotifyText.failed(forFinishedCommandExitCode: 0) == false)
        #expect(NotifyText.failed(forFinishedCommandExitCode: nil) == false)
        for signal in [SIGTSTP, SIGSTOP, SIGTTIN, SIGTTOU] {
            #expect(NotifyText.failed(forFinishedCommandExitCode: 128 + signal) == false)
        }
        #expect(NotifyText.failed(forFinishedCommandExitCode: 2) == true)
        #expect(NotifyText.failed(forFinishedCommandExitCode: 130) == true)
    }

    @Test func finishedCommandTitleFollowsTheShellExitCode() {
        #expect(NotifyText.title(forFinishedCommand: "make", exitCode: 0) == "make finished")
        #expect(NotifyText.title(forFinishedCommand: "make", exitCode: 2) == "make failed (exit 2)")
        #expect(NotifyText.title(forFinishedCommand: "make", exitCode: 130) == "make failed (exit 130)")
        for signal in [SIGTSTP, SIGSTOP, SIGTTIN, SIGTTOU] {
            #expect(NotifyText.title(forFinishedCommand: "make", exitCode: 128 + signal) == "make stopped")
        }
        #expect(NotifyText.title(forFinishedCommand: "make", exitCode: nil) == "make ended")
        #expect(NotifyText.title(forFinishedCommand: nil, exitCode: 0) == "command finished")
        #expect(NotifyText.title(forFinishedCommand: "", exitCode: 1) == "command failed (exit 1)")
    }

    @Test func commandTitleFollowsExitStatus() {
        #expect(NotifyText.title(forCommand: ["/usr/bin/make", "test"], status: .exited(0)) == "make finished")
        #expect(NotifyText.title(forCommand: ["make"], status: .exited(2)) == "make failed (exit 2)")
        #expect(NotifyText.title(forCommand: ["make"], status: .signaled(SIGTERM)) == "make failed (SIGTERM)")
        #expect(NotifyText.title(forCommand: ["make"], status: .signaled(SIGINT)) == "make failed (SIGINT)")
        #expect(NotifyText.signalName(42) == "signal 42")
    }

    @Test func commandMessageJoinsArgv() {
        #expect(NotifyText.message(forCommand: ["sh", "-c", "exit 3"]) == "sh -c exit 3")
        #expect(NotifyText.message(forCommand: ["x", String(repeating: "y", count: 3000)]).utf8.count == 2048)
    }

    @Test func cleanDropsControlCharactersAndCutsOnCharacterBoundary() {
        #expect(NotifyText.clean("a\u{07}b\nc\u{1B}[0m", maxBytes: 100) == "ab\nc[0m")
        #expect(NotifyText.clean("あいう", maxBytes: 7) == "あい")
        #expect(NotifyText.clean("abc", maxBytes: 3) == "abc")
    }

    @Test func trailingNewlinesAreDropped() {
        #expect(NotifyText.trimmingTrailingNewlines("hi\n\n") == "hi")
        #expect(NotifyText.trimmingTrailingNewlines("a\r\n") == "a")
        #expect(NotifyText.trimmingTrailingNewlines("\n") == "")
        #expect(NotifyText.trimmingTrailingNewlines("a\nb") == "a\nb")
    }
}
