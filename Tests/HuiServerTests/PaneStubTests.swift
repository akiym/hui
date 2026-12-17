import Foundation
import Testing

@testable import HuiDaemon
@testable import HuiServer

#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

private struct StubFixture {
    let state: URL
    let directory: PaneDirectory
    let master: Int32
    let slavePath: String

    init() throws {
        state = try shortTemporaryDirectory()
        directory = try PaneDirectory.create(in: ServerPaths(directory: state), pane: UUID())
        let pty = try PaneHost.openPTY()
        // macOS の posix_openpt は CLOEXEC を付けないので、並行するテストの子に漏らさない
        _ = fcntl(pty.master, F_SETFD, FD_CLOEXEC)
        _ = fcntl(pty.master, F_SETFL, fcntl(pty.master, F_GETFL) | O_NONBLOCK)
        master = pty.master
        slavePath = pty.slavePath
    }

    func spec(path: String, argv: [String], env: [String: String] = ["PATH": "/usr/bin:/bin"], cwd: String = "/")
        -> PaneSpec
    {
        PaneSpec(tty: slavePath, cwd: cwd, path: path, argv: argv, env: env)
    }

    /// launchd が渡す既定の環境の代わりに、シェルへ漏れてはいけない変数を持たせて起こす
    func startStub() throws -> SpawnedProcess {
        try SpawnedProcess(
            builtExecutable("huid").path, ["--pane-stub", directory.url.path],
            env: [
                "PATH": "/usr/bin:/bin", "XPC_SERVICE_NAME": "com.akiym.hui.pane.test", "STUB_ONLY": "1",
                "SWIFT_BACKTRACE": "enable=no",
            ])
    }

    /// marker を含むまで(EOF や EIO の後も deadline まで)master を読む
    func read(until marker: String, seconds: Double = 5) -> String {
        var out = Data()
        var buf = [UInt8](repeating: 0, count: 4096)
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            let n = buf.withUnsafeMutableBytes { Glue.read(master, $0.baseAddress, $0.count) }
            if n > 0 {
                out.append(contentsOf: buf[0..<n])
                if String(decoding: out, as: UTF8.self).contains(marker) { break }
            } else {
                usleep(10_000)
            }
        }
        return String(decoding: out, as: UTF8.self)
    }

    func cleanUp() {
        _ = Glue.close(master)
        try? FileManager.default.removeItem(at: state)
    }
}

private enum Glue {
    #if canImport(Darwin)
    static func read(_ fd: Int32, _ buf: UnsafeMutableRawPointer?, _ n: Int) -> Int { Darwin.read(fd, buf, n) }
    static func close(_ fd: Int32) -> Int32 { Darwin.close(fd) }
    #else
    static func read(_ fd: Int32, _ buf: UnsafeMutableRawPointer?, _ n: Int) -> Int { Glibc.read(fd, buf, n) }
    static func close(_ fd: Int32) -> Int32 { Glibc.close(fd) }
    #endif
}

private func exists(_ url: URL, _ name: String) -> Bool {
    FileManager.default.fileExists(atPath: url.appendingPathComponent(name).path)
}

private func mode(_ path: String) throws -> Int {
    let attributes = try FileManager.default.attributesOfItem(atPath: path)
    return (attributes[.posixPermissions] as? NSNumber)?.intValue ?? -1
}

@Test func stubStartsShellWithControllingTTYAndReportsPIDs() async throws {
    let fixture = try StubFixture()
    defer { fixture.cleanUp() }
    try fixture.directory.writeSpec(
        fixture.spec(path: "/bin/sh", argv: ["sh", "-c", "echo ctty-$((1+1)) > /dev/tty; echo pid-$$-end; exit 7"]))
    let stub = try fixture.startStub()

    let out = fixture.read(until: "-end")
    #expect(out.contains("ctty-2"))
    try await waitUntil("exit") { fixture.directory.readExit() != nil }
    #expect(stub.finish().code == 0)

    let pids = try #require(fixture.directory.readPIDs())
    #expect(pids.stub == stub.pid)
    #expect(out.contains("pid-\(pids.shell)-end"))
    #expect(fixture.directory.readExit() == .exited(7))
    #expect(fixture.directory.readError() == nil)
}

@Test func stubPassesExactEnvironmentAndArgv0() async throws {
    let fixture = try StubFixture()
    defer { fixture.cleanUp() }
    let output = fixture.state.appendingPathComponent("out")
    let env = ["A": "x\u{1b}[1my", "B": "line1\nline2", "C": "k=v", "D": "日本語"]
    let script =
        "echo \"$0\" > '\(output.path).argv0'; pwd > '\(output.path).cwd'; exec /usr/bin/env > '\(output.path)'"
    // /usr はどちらの OS でも symlink ではないので、pwd がそのまま一致する
    try fixture.directory.writeSpec(fixture.spec(path: "/bin/sh", argv: ["-sh", "-c", script], env: env, cwd: "/usr"))
    let stub = try fixture.startStub()
    try await waitUntil("exit") { fixture.directory.readExit() != nil }
    _ = stub.finish()
    #expect(fixture.directory.readExit() == .exited(0))

    let printed = try String(contentsOf: output, encoding: .utf8)
    for (key, value) in env { #expect(printed.contains("\(key)=\(value)\n")) }
    #expect(!printed.contains("XPC_SERVICE_NAME="))
    #expect(!printed.contains("STUB_ONLY="))
    #expect(try String(contentsOfFile: output.path + ".argv0", encoding: .utf8) == "-sh\n")
    #expect(try String(contentsOfFile: output.path + ".cwd", encoding: .utf8) == "/usr\n")
}

@Test func stubReportsTerminatingSignal() async throws {
    let fixture = try StubFixture()
    defer { fixture.cleanUp() }
    try fixture.directory.writeSpec(fixture.spec(path: "/bin/sh", argv: ["sh", "-c", "kill -TERM $$; sleep 5"]))
    let stub = try fixture.startStub()
    try await waitUntil("exit") { fixture.directory.readExit() != nil }
    _ = stub.finish()
    #expect(fixture.directory.readExit() == .signaled(SIGTERM))
}

@Test func stubRemovesSpecBeforeStartingShell() async throws {
    let fixture = try StubFixture()
    defer { fixture.cleanUp() }
    try fixture.directory.writeSpec(fixture.spec(path: "/bin/sleep", argv: ["sleep", "30"]))
    #expect(exists(fixture.directory.url, "spec.json"))
    let stub = try fixture.startStub()
    try await waitUntil("pid") { exists(fixture.directory.url, "pid") }
    let leftovers = try FileManager.default.contentsOfDirectory(atPath: fixture.directory.url.path)
    #expect(leftovers.allSatisfy { !$0.contains("spec") })
    let pids = try #require(fixture.directory.readPIDs())
    kill(pids.shell, SIGKILL)
    _ = stub.finish()
    #expect(fixture.directory.readExit() == .signaled(SIGKILL))
}

@Test func stubWithoutSpecDoesNothing() throws {
    let fixture = try StubFixture()
    defer { fixture.cleanUp() }
    let result = try fixture.startStub().finish()
    #expect(result.code == 0)
    #expect(!exists(fixture.directory.url, "pid"))
    #expect(!exists(fixture.directory.url, "error"))
    #expect(!exists(fixture.directory.url, "exit"))
}

@Test func stubWritesErrorWhenSpecIsUndecodable() throws {
    let fixture = try StubFixture()
    defer { fixture.cleanUp() }
    try Data("{\"tty\":".utf8).write(to: fixture.directory.url.appendingPathComponent("spec.json"))
    let result = try fixture.startStub().finish()
    #expect(result.code == 1)
    #expect(fixture.directory.readError()?.hasPrefix("could not read the pane spec") == true)
    #expect(!exists(fixture.directory.url, "pid"))
    let leftovers = try FileManager.default.contentsOfDirectory(atPath: fixture.directory.url.path)
    #expect(leftovers.allSatisfy { !$0.contains("spec") })
}

@Test func stubWritesErrorWhenTTYIsMissing() throws {
    let fixture = try StubFixture()
    defer { fixture.cleanUp() }
    var spec = fixture.spec(path: "/usr/bin/true", argv: ["true"])
    spec.tty = "/nonexistent/tty"
    try fixture.directory.writeSpec(spec)
    let result = try fixture.startStub().finish()
    #expect(result.code == 1)
    #expect(fixture.directory.readError() != nil)
    #expect(!exists(fixture.directory.url, "pid"))
    #expect(!exists(fixture.directory.url, "spec.json"))
}

@Test func stubIgnoresSIGTERM() async throws {
    let fixture = try StubFixture()
    defer { fixture.cleanUp() }
    try fixture.directory.writeSpec(fixture.spec(path: "/bin/sleep", argv: ["sleep", "30"]))
    let stub = try fixture.startStub()
    try await waitUntil("pid") { fixture.directory.readPIDs() != nil }
    let pids = try #require(fixture.directory.readPIDs())
    defer {
        kill(pids.shell, SIGKILL)
        _ = stub.finish()
    }

    kill(stub.pid, SIGTERM)
    try await Task.sleep(for: .milliseconds(200))
    // stub はテストの子なので、死んでいてもゾンビとして kill(pid, 0) が通る。waitpid で見る
    var status: Int32 = 0
    #expect(waitpid(stub.pid, &status, WNOHANG) == 0)
    #expect(kill(pids.shell, 0) == 0)
}

@Test func paneDirectoryIsPrivateAndUniquePerLaunch() throws {
    let state = try shortTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: state) }
    let paths = ServerPaths(directory: state)
    let pane = UUID()
    let first = try PaneDirectory.create(in: paths, pane: pane)
    let second = try PaneDirectory.create(in: paths, pane: pane)
    #expect(first.url != second.url)
    #expect(
        first.url.deletingLastPathComponent().standardizedFileURL == PaneDirectory.root(in: paths).standardizedFileURL)
    #expect(first.url.lastPathComponent.hasPrefix(pane.uuidString + "."))
    #expect(try mode(first.url.path) == 0o700)

    let spec = PaneSpec(tty: "/dev/null", cwd: "/", path: "/bin/sh", argv: ["sh"], env: ["TOKEN": "secret"])
    try first.writeSpec(spec)
    try first.writePIDs(shell: 100, stub: 101)
    try first.writeExit(rawStatus: 7 << 8)
    first.writeError("boom")
    for name in ["spec.json", "pid", "exit", "error"] {
        #expect(try mode(first.url.appendingPathComponent(name).path) == 0o600)
    }
    #expect(first.readPIDs()?.shell == 100)
    #expect(first.readPIDs()?.stub == 101)
    #expect(first.readExit() == .exited(7))
    #expect(first.readError() == "boom")
    #expect(try first.takeSpec() == spec)
    #expect(try first.takeSpec() == nil)

    first.remove()
    #expect(!FileManager.default.fileExists(atPath: first.url.path))
}
