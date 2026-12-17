import Foundation
import HuiCore
import Testing

@testable import HuiDaemon
@testable import HuiServer

private func makePane(resolveName: @escaping (pid_t) -> String? = ProcessName.of) throws -> ServerPane {
    let command = ShellCommand.make(
        command: ["/bin/sh", "-c", "read line"], integration: .none, env: ["PATH": "/usr/bin:/bin"],
        loginShell: "/bin/sh", home: "/tmp", fileExists: { _ in false })
    let helper = builtExecutable("huid")
    let host = try PaneHost(id: UUID(), cwd: "/tmp", command: command, cols: 80, rows: 24, home: "/tmp", helper: helper)
    return try ServerPane(
        host: host, scrollbackLines: ServerPane.defaultScrollbackLines, helperName: helper.lastPathComponent,
        resolveName: resolveName)
}

/// 見直しを繰り返して、名前が condition を満たすまで待つ。流すと返した名前を順に集める
private func refreshUntil(
    _ pane: ServerPane, pushed: inout [String?], seconds: Double = 5,
    _ condition: (String?) -> Bool
) throws {
    let deadline = Date().addingTimeInterval(seconds)
    while !condition(pane.processName) {
        if pane.refreshProcess() { pushed.append(pane.processName) }
        guard Date() < deadline else { throw WaitTimeout(what: "process name") }
        usleep(10_000)
    }
}

@Test func settlesOnTheShellWithoutEverPushingTheHelper() throws {
    let pane = try makePane()
    defer { pane.host.close() }
    var pushed: [String?] = []
    try refreshUntil(pane, pushed: &pushed) { $0 != nil }
    // macOS の /bin/sh は選択中のシェルを再 exec するので名前は固定の文字列にできない
    let shell = try #require(pane.processName)
    #expect(pushed == [shell])
}

@Test func nameIsNotResolvedAgainWhileTheForegroundGroupIsUnchanged() throws {
    let calls = Box(0)
    let pane = try makePane(resolveName: {
        calls.value += 1
        return ProcessName.of($0)
    })
    defer { pane.host.close() }
    var pushed: [String?] = []
    try refreshUntil(pane, pushed: &pushed) { $0 != nil }
    let settled = calls.value
    for _ in 0..<10 { #expect(!pane.refreshProcess()) }
    #expect(calls.value == settled)
}

@Test func unresolvableNameIsRetriedAndNotPushed() throws {
    let calls = Box(0)
    let pane = try makePane(resolveName: { _ in
        calls.value += 1
        return nil
    })
    defer { pane.host.close() }
    // 子が TIOCSCTTY を終えるまで tcgetpgrp は前景を返さず、名前引きに進まない。最初の 1 回を待ってから数える
    let deadline = Date().addingTimeInterval(5)
    while calls.value == 0 {
        #expect(!pane.refreshProcess())
        guard Date() < deadline else { throw WaitTimeout(what: "first resolve") }
        usleep(10_000)
    }
    let first = calls.value
    for _ in 0..<5 { #expect(!pane.refreshProcess()) }
    #expect(calls.value == first + 5)
    #expect(pane.processName == nil)
}

private func listedProcess(_ client: ServerClient, _ pane: UUID) async throws -> String? {
    try #require(try await client.list().first { $0.pane == pane }).process
}

@Suite(.serialized) struct ProcessNameServerTests {
    @Test func pushesShellThenForegroundThenShell() async throws {
        try await withRelays { relays, client in
            let events = collectProcess(on: client)
            let pane = UUID()
            let relay = relays.attach(pane)
            _ = try await relay.waitForAttach()
            try await waitUntil("shell pushed") { events.value.contains { $0.process != nil } }
            // macOS の /bin/sh は選択中のシェルを再 exec するので名前は固定の文字列にできない
            let shell = try #require(events.value.first?.process)
            #expect(events.value.first?.pane == pane)
            relay.type("sleep 30\n")
            try await waitUntil("sleep pushed") { events.value.last?.process == "sleep" }
            #expect(try await listedProcess(client, pane) == "sleep")
            relay.type("\u{03}")
            try await waitUntil("shell again") { events.value.count == 3 }
            #expect(events.value.map(\.process) == [shell, "sleep", shell])
            #expect(try await listedProcess(client, pane) == shell)
        }
    }
}
