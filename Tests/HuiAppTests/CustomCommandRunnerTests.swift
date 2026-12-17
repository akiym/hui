import Foundation
import Testing

@testable import hui

@Suite struct CustomCommandRunnerTests {
    @Test func runsInCwdWithBothEnvironmentVariables() async throws {
        let directory = try shortTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let output = directory.appending(path: "out.txt")
        let temporary = directory.appending(path: "out.tmp")
        CustomCommandRunner.run(
            "printf '%s\\n%s\\n%s\\n' \"$HUI_ACTIVE_PANE_CWD\" \"$HERDR_ACTIVE_PANE_CWD\" \"$PWD\" > '\(temporary.path)' && mv '\(temporary.path)' '\(output.path)'",
            cwd: directory.path)
        // `>` はファイルを先に作ってから書くので、mv で完成品だけを out.txt に置く
        let deadline = Date().addingTimeInterval(10)
        while !FileManager.default.fileExists(atPath: output.path), Date() < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        let lines = try String(contentsOf: output, encoding: .utf8).split(separator: "\n").map(String.init)
        #expect(lines.count == 3)
        #expect(lines[0] == directory.path)
        #expect(lines[1] == directory.path)
        #expect(
            URL(fileURLWithPath: lines[2]).resolvingSymlinksInPath().path == directory.resolvingSymlinksInPath().path)
    }
}
