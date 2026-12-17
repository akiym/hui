import Foundation
import Testing

@testable import HuiServer

@Test func fnv1a64MatchesReferenceVectors() {
    #expect(LaunchdJob.fnv1a64("".utf8) == 0xcbf2_9ce4_8422_2325)
    #expect(LaunchdJob.fnv1a64("a".utf8) == 0xaf63_dc4c_8601_ec8c)
    #expect(LaunchdJob.fnv1a64("/Users/someone/.local/state/hui".utf8) == 0x51f9_73fd_981c_2e30)
}

@Test func stateHashIsStableHexAndDiffersByPath() {
    let a = LaunchdJob.stateHash(of: URL(fileURLWithPath: "/nonexistent/hui-a/state", isDirectory: true))
    let b = LaunchdJob.stateHash(of: URL(fileURLWithPath: "/nonexistent/hui-b/state", isDirectory: true))
    #expect(a.count == 16)
    #expect(a == a.lowercased())
    #expect(a.allSatisfy { $0.isHexDigit })
    #expect(a != b)
    #expect(a == LaunchdJob.stateHash(of: URL(fileURLWithPath: "/nonexistent/hui-a/state/", isDirectory: true)))
}

@Test func labelCarriesPrefixPidAndTime() {
    let label = LaunchdJob.label(stateHash: "0123456789abcdef", pid: 42, nanos: 1_700_000_000_123_456_789)
    #expect(label == "com.akiym.hui.huid.0123456789abcdef.42.1700000000123456789")
    #expect(label.hasPrefix(LaunchdJob.prefix(stateHash: "0123456789abcdef")))
    #expect(LaunchdJob.prefix(stateHash: "0123456789abcdef") == "com.akiym.hui.huid.0123456789abcdef.")
}

@Test func plistDescribesOneShotDetachJob() {
    let paths = ServerPaths(directory: URL(fileURLWithPath: "/Users/someone/.local/state/hui", isDirectory: true))
    let plist = LaunchdJob.plist(
        label: "com.akiym.hui.huid.x.1.2",
        executable: URL(fileURLWithPath: "/Applications/hui.app/Contents/MacOS/huid"), paths: paths)
    #expect(plist.hasPrefix("<?xml version=\"1.0\" encoding=\"UTF-8\"?>"))
    #expect(plist.contains("<key>Label</key>\n  <string>com.akiym.hui.huid.x.1.2</string>"))
    #expect(
        plist.contains(
            """
              <key>ProgramArguments</key>
              <array>
                <string>/Applications/hui.app/Contents/MacOS/huid</string>
                <string>--detach</string>
                <string>--state-dir</string>
                <string>/Users/someone/.local/state/hui</string>
              </array>
            """))
    #expect(plist.contains("<key>RunAtLoad</key>\n  <true/>"))
    #expect(plist.contains("<key>KeepAlive</key>\n  <false/>"))
    #expect(plist.contains("<key>ProcessType</key>\n  <string>Interactive</string>"))
    #expect(plist.contains("<key>StandardOutPath</key>\n  <string>/Users/someone/.local/state/hui/huid.log</string>"))
    #expect(plist.contains("<key>StandardErrorPath</key>\n  <string>/Users/someone/.local/state/hui/huid.log</string>"))
    #expect(!plist.contains("EnvironmentVariables"))
}

@Test func plistEscapesXMLSpecialCharacters() {
    let paths = ServerPaths(directory: URL(fileURLWithPath: "/tmp/a&b<c>\"d\"/state", isDirectory: true))
    let plist = LaunchdJob.plist(label: "l", executable: URL(fileURLWithPath: "/x/huid"), paths: paths)
    #expect(plist.contains("<string>/tmp/a&amp;b&lt;c&gt;&quot;d&quot;/state</string>"))
    #expect(plist.contains("<string>/tmp/a&amp;b&lt;c&gt;&quot;d&quot;/state/huid.log</string>"))
    #expect(LaunchdJob.xmlEscaped("a&b<c>\"d\"") == "a&amp;b&lt;c&gt;&quot;d&quot;")
}

@Test func staleLabelsPicksFinishedJobsOfOwnPrefixOnly() {
    let output = """
        PID\tStatus\tLabel
        -\t0\tcom.akiym.hui.huid.aaaa.10.1
        123\t0\tcom.akiym.hui.huid.aaaa.11.2
        -\t0\tcom.akiym.hui.huid.bbbb.12.3
        456\t0\tcom.apple.Finder
        -\t-9\tcom.akiym.hui.huid.aaaa.13.4

        """
    #expect(
        LaunchdJob.staleLabels(in: output, prefix: "com.akiym.hui.huid.aaaa.") == [
            "com.akiym.hui.huid.aaaa.10.1", "com.akiym.hui.huid.aaaa.13.4",
        ])
    #expect(LaunchdJob.staleLabels(in: "", prefix: "com.akiym.hui.huid.aaaa.") == [])
}

@Test func runningPIDsPairsOwnLabelsWithTheirPID() {
    let output = """
        PID\tStatus\tLabel
        -\t0\tcom.akiym.hui.pane.aaaa.10.1
        123\t0\tcom.akiym.hui.pane.aaaa.11.2
        789\t0\tcom.akiym.hui.pane.bbbb.12.3
        456\t0\tcom.apple.Finder

        """
    let pairs = LaunchdJob.runningPIDs(in: output, prefix: "com.akiym.hui.pane.aaaa.")
    #expect(pairs.map(\.label) == ["com.akiym.hui.pane.aaaa.10.1", "com.akiym.hui.pane.aaaa.11.2"])
    #expect(pairs.map(\.pid) == [nil, 123])
}

@Test func pidOfLabelParsesOwnLabelsOnly() {
    let prefix = "com.akiym.hui.huid.aaaa."
    #expect(LaunchdJob.pid(ofLabel: prefix + "123.456", prefix: prefix) == 123)
    #expect(LaunchdJob.pid(ofLabel: "com.akiym.hui.huid.bbbb.123.456", prefix: prefix) == nil)
    #expect(LaunchdJob.pid(ofLabel: prefix + "123", prefix: prefix) == nil)
    #expect(LaunchdJob.pid(ofLabel: prefix + "123.", prefix: prefix) == nil)
    #expect(LaunchdJob.pid(ofLabel: prefix + "abc.456", prefix: prefix) == nil)
    #expect(LaunchdJob.pid(ofLabel: prefix + "1.2.3", prefix: prefix) == nil)
}

@Test func labelOfPlistFileNameStripsExtension() {
    #expect(LaunchdJob.label(ofPlistFileName: "x.plist") == "x")
    #expect(LaunchdJob.label(ofPlistFileName: "x.txt") == nil)
}

@Test func genericPlistCarriesArgumentsAndEnvironmentEscaped() {
    let plist = LaunchdJob.plist(
        label: "com.akiym.hui.e2e.1.2", arguments: ["/x/hui", "a&b"],
        environment: ["HUI_TEST_ROOT": "/tmp/hui-1", "Z": "<v>"],
        standardOutPath: "/dev/null", standardErrorPath: "/tmp/hui-1/app.stderr")
    #expect(
        plist.contains(
            "<key>ProgramArguments</key>\n  <array>\n    <string>/x/hui</string>\n    <string>a&amp;b</string>\n  </array>"
        ))
    #expect(
        plist.contains(
            "<key>EnvironmentVariables</key>\n  <dict>\n    <key>HUI_TEST_ROOT</key>\n    <string>/tmp/hui-1</string>\n    <key>Z</key>\n    <string>&lt;v&gt;</string>\n  </dict>"
        ))
    #expect(plist.contains("<key>KeepAlive</key>\n  <false/>"))
    #expect(plist.contains("<key>StandardOutPath</key>\n  <string>/dev/null</string>"))
    #expect(plist.contains("<key>StandardErrorPath</key>\n  <string>/tmp/hui-1/app.stderr</string>"))
}

@Test func genericPlistOmitsEmptyEnvironment() {
    let plist = LaunchdJob.plist(
        label: "l", arguments: ["/x"], environment: [:], standardOutPath: "/dev/null", standardErrorPath: "/dev/null")
    #expect(!plist.contains("EnvironmentVariables"))
}

@Test func labelsPicksOwnPrefixWhetherRunningOrNot() {
    let output =
        "PID\tStatus\tLabel\n-\t0\tcom.akiym.hui.e2e.10.1\n123\t0\tcom.akiym.hui.e2e.11.2\n-\t0\tcom.akiym.hui.huid.aaaa.12.3\n"
    #expect(
        LaunchdJob.labels(in: output, prefix: "com.akiym.hui.e2e.") == [
            "com.akiym.hui.e2e.10.1", "com.akiym.hui.e2e.11.2",
        ])
}

@Test func printedPIDReadsTopLevelPidOnly() {
    let output =
        "gui/501/l = {\n\tactive count = 1\n\tstate = running\n\tpid = 4242\n\tendpoints = {\n\t\tpid = 1\n\t}\n}\n"
    #expect(LaunchdJob.printedPID(output) == 4242)
    #expect(LaunchdJob.printedPID("gui/501/l = {\n\tstate = not running\n}\n") == nil)
}

@Test func printedLastExitCodeIgnoresSignalAndNeverExited() {
    #expect(LaunchdJob.printedLastExitCode("gui/501/l = {\n\tlast exit code = 0\n}\n") == 0)
    #expect(LaunchdJob.printedLastExitCode("gui/501/l = {\n\tlast exit code = 3\n}\n") == 3)
    #expect(LaunchdJob.printedLastExitCode("gui/501/l = {\n\tlast exit code = (never exited)\n}\n") == nil)
    #expect(LaunchdJob.printedLastExitCode("gui/501/l = {\n\tlast terminating signal = Killed: 9\n}\n") == nil)
}

@Test func printedLastExitCodeIgnoresTrailingDescription() {
    #expect(LaunchdJob.printedLastExitCode("\tlast exit code = 78: EX_CONFIG\n") == 78)
    #expect(LaunchdJob.printedLastExitCode("\tlast exit code = 1\n") == 1)
}

@Test func plistSafeEnvironmentDropsXMLIllegalEntries() {
    let safe = LaunchdJob.plistSafeEnvironment([
        "ESC": "\u{1B}[1m", "CR": "a\rb", "DEL": "a\u{7F}", "NUL": "a\u{0}",
        "FFFE": "a\u{FFFE}", "FFFF": "a\u{FFFF}",
        "TAB": "a\tb", "NL": "a\nb", "PLAIN": "/usr/bin:日本語",
        "BAD\u{1}NAME": "x",
    ])
    #expect(Set(safe.keys) == ["TAB", "NL", "PLAIN"])
    #expect(safe["TAB"] == "a\tb")
}

@Test func paneLabelRoundTripsOwnerPID() {
    let label = LaunchdJob.paneLabel(stateHash: "00ff", pid: 123, nanos: 456)
    #expect(label == "com.akiym.hui.pane.00ff.123.456")
    #expect(LaunchdJob.panePrefix(stateHash: "00ff") == "com.akiym.hui.pane.00ff.")
    #expect(LaunchdJob.pid(ofLabel: label, prefix: LaunchdJob.panePrefix(stateHash: "00ff")) == 123)
    #expect(LaunchdJob.pid(ofLabel: label, prefix: LaunchdJob.prefix(stateHash: "00ff")) == nil)
}

@Test func panePlistHasNoEnvironmentAndEscapesArguments() {
    let plist = LaunchdJob.panePlist(
        label: "com.akiym.hui.pane.00ff.1.2", arguments: ["/tmp/a b/huid", "--pane-stub", "/tmp/x & y/panes/id"],
        logPath: "/tmp/x & y/huid.log")
    #expect(!plist.contains("EnvironmentVariables"))
    #expect(
        plist.contains(
            """
              <key>ProgramArguments</key>
              <array>
                <string>/tmp/a b/huid</string>
                <string>--pane-stub</string>
                <string>/tmp/x &amp; y/panes/id</string>
              </array>
            """))
    #expect(plist.contains("<key>Label</key>\n  <string>com.akiym.hui.pane.00ff.1.2</string>"))
    #expect(plist.contains("<key>RunAtLoad</key>\n  <true/>"))
    #expect(plist.contains("<key>KeepAlive</key>\n  <false/>"))
    #expect(plist.contains("<key>ProcessType</key>\n  <string>Interactive</string>"))
    #expect(plist.contains("<key>StandardOutPath</key>\n  <string>/tmp/x &amp; y/huid.log</string>"))
    #expect(plist.contains("<key>StandardErrorPath</key>\n  <string>/tmp/x &amp; y/huid.log</string>"))
}
