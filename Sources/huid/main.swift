import Foundation
import HuiCore
import HuiDaemon
import HuiServer

func fail(_ message: String, code: Int32) -> Never {
    FileHandle.standardError.write(Data("huid: \(message)\n".utf8))
    exit(code)
}

if CommandLine.arguments.dropFirst().first == "--exec-in-tty" {
    execInTTY(CommandLine.arguments.dropFirst(2))
}
if CommandLine.arguments.dropFirst().first == "--pane-stub" {
    guard CommandLine.arguments.count == 3 else { fail("--pane-stub needs a directory", code: 2) }
    guard let helper = currentExecutable() else { fail("could not locate the huid executable", code: 1) }
    PaneStub.run(directory: URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true), helper: helper)
}

var directory: URL?
var shutdown = false
var detach = false
var arguments = CommandLine.arguments.dropFirst()
while let argument = arguments.popFirst() {
    switch argument {
    case "--state-dir":
        guard let value = arguments.popFirst() else { fail("--state-dir needs a directory", code: 2) }
        directory = URL(fileURLWithPath: value, isDirectory: true)
    case "--shutdown":
        shutdown = true
        if let value = arguments.first, !value.hasPrefix("--") {
            directory = URL(fileURLWithPath: value, isDirectory: true)
            arguments.removeFirst()
        }
    case "--detach":
        detach = true
    default:
        fail("unknown argument: \(argument)", code: 2)
    }
}
// launchd のジョブとして起きる起動役。本物を別セッションに起こして終わることで、ジョブを bootout しても本物が残る
if detach {
    guard !shutdown, let directory else { fail("--detach needs --state-dir", code: 2) }
    guard let executable = currentExecutable() else { fail("could not locate the huid executable", code: 1) }
    do {
        _ = try DaemonLauncher.spawn(executable: executable, paths: ServerPaths(directory: directory))
    } catch {
        fail("could not start huid: \(error)", code: 1)
    }
    exit(0)
}

let paths = directory.map { ServerPaths(directory: $0) } ?? ServerPaths.current

if shutdown {
    let done = DispatchSemaphore(value: 0)
    // トップレベルは main actor なので、素の Task は wait() で塞いだ main スレッドを待って永遠に走らない
    Task.detached {
        await ServerClient.shutdownIfRunning(socketPath: paths.socket.path)
        done.signal()
    }
    done.wait()
    exit(0)
}

guard let helper = currentExecutable() else { fail("could not locate the huid executable", code: 1) }

do {
    #if os(macOS)
    let server = try Server(
        paths: paths, version: Hui.version, helper: helper, paneIsolation: .jobs(.launchctl(paths: paths)))
    #else
    let server = try Server(paths: paths, version: Hui.version, helper: helper)
    #endif
    server.run()
} catch ServerError.alreadyRunning {
    exit(0)
} catch {
    fail("\(error)", code: 1)
}
