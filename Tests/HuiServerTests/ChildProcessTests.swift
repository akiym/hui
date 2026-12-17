import Foundation
import Testing

@testable import HuiServer

#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

// シグナルの処理はプロセス全体のものなので、run を並行に呼ぶと退避と復元が食い違う
@Suite(.serialized) struct ChildProcessTests {
    @Test func childExitCodesComeBack() throws {
        #expect(try ChildProcess.run(["sh", "-c", "exit 3"]) == .exited(3))
        #expect(try ChildProcess.run(["true"]) == .exited(0))
        #expect(try ChildProcess.run(["sh", "-c", "kill -TERM $$"]) == .signaled(SIGTERM))
    }

    @Test func missingCommandIsNotFound() {
        #expect(throws: ChildProcessError.notFound("/nonexistent/x")) { try ChildProcess.run(["/nonexistent/x"]) }
    }

    @Test func parentSurvivesSIGINTWhileChildRuns() throws {
        // kill -INT 0 は swift test の driver まで巻き込みうるので使わない
        #expect(try ChildProcess.run(["sh", "-c", "kill -INT $PPID; exit 7"]) == .exited(7))
        #expect(try ChildProcess.run(["sh", "-c", "kill -INT $$"]) == .signaled(SIGINT))
    }

    @Test func signalIgnoredByTheCallerStaysIgnoredInTheChild() throws {
        // nohup や trap '' INT の下で包んだときに、子だけ ^C で死ぬようになってはいけない
        let previous = signal(SIGINT, SIG_IGN)
        defer { signal(SIGINT, previous) }
        #expect(try ChildProcess.run(["sh", "-c", "kill -INT $$; exit 5"]) == .exited(5))
        #if os(Linux)
        let ignored = try ChildProcess.run(["sh", "-c", "grep -q '^SigIgn:.*[2367abef]$' /proc/self/status"])
        #expect(ignored == .exited(0))
        #endif
    }

    @Test func onlyCleanTerminationSignalsAreReraised() {
        for signal in [SIGINT, SIGTERM, SIGHUP, SIGPIPE] {
            #expect(ChildProcess.signalToReraise(for: .signaled(signal)) == signal)
        }
        #expect(ChildProcess.signalToReraise(for: .signaled(SIGSEGV)) == nil)
        #expect(ChildProcess.signalToReraise(for: .signaled(SIGKILL)) == nil)
        #expect(ChildProcess.signalToReraise(for: .signaled(SIGQUIT)) == nil)
        #expect(ChildProcess.signalToReraise(for: .exited(130)) == nil)
    }
}
