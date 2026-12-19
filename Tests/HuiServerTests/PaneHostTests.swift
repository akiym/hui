import Foundation
import HuiCore
import Testing

@testable import HuiDaemon
@testable import HuiServer

#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

private func makeHost(_ script: String, cols: UInt16 = 80, rows: UInt16 = 24) throws -> PaneHost {
    let command = ShellCommand.make(
        command: ["/bin/sh", "-c", script], integration: .none, env: ["PATH": "/usr/bin:/bin"],
        loginShell: "/bin/sh", home: "/tmp", fileExists: { _ in false })
    return try PaneHost(
        id: UUID(), cwd: "/tmp", command: command, cols: cols, rows: rows, home: "/tmp", helper: builtExecutable("huid")
    )
}

/// EOF か deadline まで読む
private func drain(_ host: PaneHost, seconds: Double = 5) -> String {
    var out = Data()
    var buf = [UInt8](repeating: 0, count: 4096)
    let deadline = Date().addingTimeInterval(seconds)
    while Date() < deadline {
        let n = host.read(into: &buf)
        if n > 0 { out.append(contentsOf: buf[0..<n]) } else if n == 0 { break } else { usleep(10_000) }
    }
    return String(decoding: out, as: UTF8.self)
}

/// marker が出るか deadline まで読む
private func readUntil(_ host: PaneHost, _ marker: String, seconds: Double = 5) -> Bool {
    var out = Data()
    var buf = [UInt8](repeating: 0, count: 4096)
    let deadline = Date().addingTimeInterval(seconds)
    while Date() < deadline {
        let n = host.read(into: &buf)
        if n > 0 {
            out.append(contentsOf: buf[0..<n])
            if String(decoding: out, as: UTF8.self).contains(marker) { return true }
        } else if n == 0 {
            return false
        } else {
            usleep(10_000)
        }
    }
    return false
}

/// PTY の EOF は子が tty を閉じた時点で届き、子が回収できるようになるのはその後なので、終わるまで待つ
private func waitForExit(_ host: PaneHost, seconds: Double = 5) -> HuiServer.ExitStatus? {
    let deadline = Date().addingTimeInterval(seconds)
    while Date() < deadline {
        if let status = host.reap() { return status }
        usleep(10_000)
    }
    return host.reap()
}

@Test func spawnsShellWithControllingTTYAndSize() throws {
    let host = try makeHost("echo ctty-ok > /dev/tty; stty size; pwd; echo $PWD")
    defer { host.close() }
    let out = drain(host)
    #expect(out.contains("ctty-ok"))
    #expect(out.contains("24 80"))
    #expect(out.contains("/tmp"))
    #expect(waitForExit(host) == .exited(0))
}

@Test func writeReachesChildAndResizeIsVisible() throws {
    let host = try makeHost("read line; echo got:$line; stty size")
    defer { host.close() }
    host.resize(cols: 100, rows: 30)
    try host.write(Data("hello\n".utf8))
    let out = drain(host)
    #expect(out.contains("got:hello"))
    #expect(out.contains("30 100"))
}

@Test func hangupTerminatesChild() throws {
    let host = try makeHost("sleep 30")
    defer { host.close() }
    // helper が TIOCSCTTY を取るまで前面プロセスグループは無いので、固定の待ちではなく現れるまで待つ
    let ttyDeadline = Date().addingTimeInterval(5)
    while host.foregroundPID <= 0, Date() < ttyDeadline { usleep(10_000) }
    #expect(host.foregroundPID > 0)
    host.sendHangup()
    #expect(waitForExit(host) == .signaled(SIGHUP))
}

@Test func missingCwdFallsBackToHome() throws {
    let command = ShellCommand.make(
        command: ["/bin/sh", "-c", "pwd"], integration: .none, env: [:], loginShell: "/bin/sh", home: "/tmp",
        fileExists: { _ in false })
    let host = try PaneHost(
        id: UUID(), cwd: "/nonexistent/dir", command: command, cols: 80, rows: 24, home: "/tmp",
        helper: builtExecutable("huid"))
    defer { host.close() }
    #expect(drain(host).contains("/tmp"))
}

@Test func tryWriteReturnsZeroWhenChildDoesNotRead() throws {
    // macOS の canonical モードは長すぎる行を捨てて書き込みが塞がらないので、raw にしてから書く
    let host = try makeHost("stty raw -echo; echo ready; sleep 30")
    defer {
        host.sendKill()
        host.close()
    }
    #expect(readUntil(host, "ready"))
    let chunk = Data(repeating: UInt8(ascii: "a"), count: 64 * 1024)
    var total = 0
    var sawFull = false
    for _ in 0..<64 {
        let n = try host.tryWrite(chunk)
        total += n
        if n == 0 {
            sawFull = true
            break
        }
    }
    #expect(sawFull)
    #expect(total > 0)
}

@Test func serverPaneCapsPendingInput() throws {
    let pane = try ServerPane(
        host: try makeHost("stty raw -echo; echo ready; sleep 30"), scrollbackLines: ServerPane.defaultScrollbackLines,
        helperName: "huid")
    defer {
        pane.host.sendKill()
        pane.host.close()
    }
    #expect(readUntil(pane.host, "ready"))
    #expect(pane.queueInput(Data(repeating: UInt8(ascii: "a"), count: 512 * 1024)))
    #expect(!pane.queueInput(Data(repeating: UInt8(ascii: "b"), count: ServerPane.maxPendingInput)))
    // 溜めた後の flushInput で PTY 側が少し受け取ることがあるので、上限を超えないことだけを見る
    #expect(pane.pendingInput.count <= ServerPane.maxPendingInput)
    #expect(pane.pendingInput.count > ServerPane.maxPendingInput / 2)
}
