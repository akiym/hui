import Foundation
import Testing

@testable import HuiDaemon
@testable import HuiServer

struct StatusCommandTests {
    @Test func statusWritesSequenceToTTY() throws {
        let directory = try shortTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let tty = directory.appendingPathComponent("tty")
        FileManager.default.createFile(atPath: tty.path, contents: nil)
        let code = StatusCommand.run(
            StatusOptions(
                state: "blocked", app: "make", message: nil, messageFromStdin: true, title: nil, kind: "question",
                progress: nil),
            ttyPath: tty.path, readStdin: { "y/n?\n" }, stderr: { _ in })
        #expect(code == 0)
        let result = try VTTerminal(cols: 20, rows: 4, scrollbackLines: 100).write(try Data(contentsOf: tty))
        #expect(
            result.reports == [
                ProgramStatusReport(
                    state: "blocked", id: nil, kind: "question", progress: nil, app: "make", title: nil, msg: "y/n?")
            ])
    }

    @Test func statusFailsWithoutTTY() {
        var err = ""
        let code = StatusCommand.run(
            StatusOptions(state: "idle"), ttyPath: "/nonexistent/tty", readStdin: { "" }, stderr: { err += $0 })
        #expect(code == 1 && err.contains("no controlling terminal"))
    }

    @Test func statusRefusesOversizedMessage() throws {
        let directory = try shortTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let tty = directory.appendingPathComponent("tty")
        var err = ""
        let code = StatusCommand.run(
            StatusOptions(state: "working", message: String(repeating: "m", count: 2049)), ttyPath: tty.path,
            readStdin: { "" }, stderr: { err += $0 })
        #expect(code == 2 && err.contains("2048"))
        #expect(!FileManager.default.fileExists(atPath: tty.path))
    }
}
