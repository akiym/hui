import Foundation
import Testing

@testable import HuiServer

#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

private func testRoot(_ paths: ServerPaths) -> [String: String] {
    ["HUI_TEST_ROOT": paths.directory.deletingLastPathComponent().path, "PATH": "/usr/bin:/bin"]
}

@Test func notifyFromOutsideAPaneReachesHui() async throws {
    try await withTestServer { paths, _, _ in
        let hui = try await connect(paths)
        defer { hui.close() }
        let got = Box<[NotifyEvent]>([])
        hui.onNotify = { got.value.append($0) }
        let result = try runHuictl(["notify", "-t", "deploy", "-s", "staging", "went", "up"], env: testRoot(paths))
        #expect(result.code == 0 && result.stderr.isEmpty)
        try await waitUntil("event arrives") { got.value.count == 1 }
        let event = got.value[0]
        #expect(
            event.pane == nil && event.title == "deploy" && event.subtitle == "staging" && event.body == "went up"
                && event.sound)
        #expect(event.failed == nil)
    }
}

@Test func notifyWithoutHuiWarnsButSucceeds() async throws {
    try await withTestServer { paths, _, _ in
        let result = try runHuictl(["notify", "hi"], env: testRoot(paths))
        #expect(result.code == 0 && result.stderr.contains("hui is not connected"))
    }
}

@Test func notifyWithoutHuidFails() throws {
    let root = try shortTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let result = try runHuictl(["notify", "hi"], env: ["HUI_TEST_ROOT": root.path, "PATH": "/usr/bin:/bin"])
    #expect(result.code == 1 && result.stderr.contains("huid is not running"))
}

@Test func notifyUsageErrorIsTwo() throws {
    let result = try runHuictl(["notify", "--pane", "nope"], env: ["PATH": "/usr/bin:/bin"])
    #expect(result.code == 2 && result.stderr.contains("usage"))
    #expect(try runHuictl(["--help"], env: [:]).code == 0)
}

@Test func wrappedCommandKeepsItsExitCodeAndNames() async throws {
    try await withTestServer { paths, _, _ in
        let hui = try await connect(paths)
        defer { hui.close() }
        let got = Box<[NotifyEvent]>([])
        hui.onNotify = { got.value.append($0) }
        let failed = try runHuictl(["notify", "--no-sound", "--", "sh", "-c", "exit 3"], env: testRoot(paths))
        #expect(failed.code == 3)
        let ok = try runHuictl(["notify", "-t", "custom", "--", "true"], env: testRoot(paths))
        #expect(ok.code == 0)
        try await waitUntil("two events") { got.value.count == 2 }
        #expect(
            got.value[0].title == "sh failed (exit 3)" && got.value[0].body == "sh -c exit 3" && !got.value[0].sound)
        #expect(got.value[0].failed == true && got.value[1].failed == false)
        #expect(got.value[1].title == "custom" && got.value[1].body == "true")
        let missing = try runHuictl(["notify", "--", "/nonexistent/x"], env: testRoot(paths))
        #expect(missing.code == 127 && missing.stderr.contains("command not found"))
        let interrupted = try runHuictl(["notify", "--", "sh", "-c", "kill -INT $$"], env: testRoot(paths))
        // シェルが ^C でスクリプトを止められるよう、huictl 自身も SIGINT で死ぬ
        #expect(interrupted.signal == SIGINT && interrupted.code == nil)
        try await waitUntil("interrupted event") { got.value.count == 3 }
        #expect(got.value[2].title == "sh failed (SIGINT)" && got.value[2].failed == true)
    }
}

@Test func interruptingAScriptStopsItAtTheWrappedCommand() throws {
    let root = try shortTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let huictl = builtExecutable("huictl").path
    let started = root.appendingPathComponent("started").path
    let bash = try SpawnedProcess(
        "/bin/bash", ["-c", "'\(huictl)' notify -- sh -c 'touch \"$0\"; exec sleep 5' '\(started)'; echo continued"],
        env: ["HUI_TEST_ROOT": root.path, "PATH": "/usr/bin:/bin", "SWIFT_BACKTRACE": "enable=no"])
    let deadline = Date().addingTimeInterval(5)
    while !FileManager.default.fileExists(atPath: started) && Date() < deadline { usleep(20_000) }
    #expect(FileManager.default.fileExists(atPath: started))
    // 端末で ^C を押したときと同じく、前面のプロセスグループ全体に SIGINT を送る
    kill(-bash.pid, SIGINT)
    let result = bash.finish()
    #expect(result.signal == SIGINT)
    #expect(!result.stdout.contains("continued"))
}

@Test func messageFromStdinAndBrokenPaneVariable() async throws {
    try await withTestServer { paths, _, _ in
        let hui = try await connect(paths)
        defer { hui.close() }
        let got = Box<[NotifyEvent]>([])
        hui.onNotify = { got.value.append($0) }
        var env = testRoot(paths)
        env["HUI_PANE"] = "garbage"
        let result = try runHuictl(["notify", "-m", "-"], env: env, stdin: "line\n\n")
        #expect(result.code == 0)
        try await waitUntil("event") { got.value.count == 1 }
        #expect(got.value[0].pane == nil && got.value[0].body == "line" && got.value[0].title == "Done")
    }
}

@Test func notifyAndStatusInsideAPane() async throws {
    try await withRelays { relays, client in
        let got = Box<[NotifyEvent]>([])
        client.onNotify = { got.value.append($0) }
        let statuses = Box<[PaneStatusEvent]>([])
        client.onPaneStatus = { statuses.value.append($0) }
        let pane = UUID()
        var env = ["PATH": "/usr/bin:/bin", "PS1": "$ "]
        env["HUI_TEST_ROOT"] = relays.paths.directory.deletingLastPathComponent().path
        let relay = relays.attach(pane, env: env)
        _ = try await relay.waitForAttach()
        let huictl = builtExecutable("huictl").path
        relay.type("\(huictl) notify built\n")
        try await waitUntil("event from pane") { got.value.count == 1 }
        #expect(got.value[0].pane == pane && got.value[0].body == "built")
        relay.type("\(huictl) status blocked --app make -m 'y/n?'; echo rc=$?\n")
        try await relay.waitForOutput("rc=0")
        // 前面が huictl のうちに読まれた報告は、シェルが前面に戻ると古い記録として消える。list ではなく通知された事実で確かめる
        try await waitUntil("status event") {
            statuses.value.contains { $0.pane == pane && $0.status?.state == "blocked" }
        }
        let status = try #require(statuses.value.first { $0.status?.state == "blocked" }?.status)
        #expect(status.app == "make" && status.msg == "y/n?")
    }
}

@Test func wrappedCommandShowsAsWorkingInsideAPane() async throws {
    try await withRelays { relays, client in
        let got = Box<[NotifyEvent]>([])
        client.onNotify = { got.value.append($0) }
        let statuses = Box<[PaneStatusEvent]>([])
        client.onPaneStatus = { statuses.value.append($0) }
        let pane = UUID()
        var env = ["PATH": "/usr/bin:/bin", "PS1": "$ "]
        env["HUI_TEST_ROOT"] = relays.paths.directory.deletingLastPathComponent().path
        let relay = relays.attach(pane, env: env)
        _ = try await relay.waitForAttach()
        let huictl = builtExecutable("huictl").path
        relay.type("\(huictl) notify -- sleep 1; echo rc=$?\n")
        try await waitUntil("working status") {
            statuses.value.contains { $0.pane == pane && $0.status?.state == "working" && $0.status?.app == "sleep" }
        }
        try await relay.waitForOutput("rc=0")
        try await waitUntil("status cleared") {
            statuses.value.last?.pane == pane && statuses.value.last?.status == nil
        }
        try await waitUntil("finish notification") { got.value.count == 1 }
        #expect(got.value[0].title == "sleep finished")
    }
}

#if os(Linux)
@Test func statusWithoutTTYFails() throws {
    // Process は制御端末を継がないので /dev/tty が開けない。swift test を端末から動かしたときのために setsid で切り離す
    let result = try runHuictl(["status", "idle"], env: ["PATH": "/usr/bin:/bin"], detachedFromTerminal: true)
    #expect(result.code == 1 && result.stderr.contains("no controlling terminal"))
}
#endif
