import Foundation
import HuiCore
import HuiServer

func printErr(_ text: String) {
    FileHandle.standardError.write(Data(text.utf8))
}

func readStdin() -> String {
    String(decoding: FileHandle.standardInput.readDataToEndOfFile(), as: UTF8.self)
}

let command: HuictlCommand
do {
    command = try HuictlCommand.parse(Array(CommandLine.arguments.dropFirst()))
} catch {
    printErr("huictl: \(error.message)\n\(HuictlCommand.usage)\n")
    exit(2)
}

switch command {
case .help:
    print(HuictlCommand.usage)
    exit(0)
case .status(let options):
    exit(StatusCommand.run(options, readStdin: readStdin, stderr: printErr))
case .notify(let options):
    let done = DispatchSemaphore(value: 0)
    let status = Box()
    // トップレベルは main actor なので、素の Task は wait() で塞いだ main スレッドを待って永遠に走らない
    Task.detached {
        status.value = await NotifyCommand.run(
            options, environment: ProcessInfo.processInfo.environment, paths: ServerPaths.current,
            clientName: "huictl \(Hui.version)", readStdin: readStdin, stderr: printErr)
        done.signal()
    }
    done.wait()
    ChildProcess.exit(with: status.value)
case .spawn(let options):
    let done = DispatchSemaphore(value: 0)
    let status = Box()
    Task.detached {
        status.value = .exited(
            await SpawnCommand.run(
                options, environment: ProcessInfo.processInfo.environment, paths: ServerPaths.current,
                clientName: "huictl \(Hui.version)", readStdin: readStdin, stderr: printErr))
        done.signal()
    }
    done.wait()
    ChildProcess.exit(with: status.value)
}

/// 書くのは `done.signal()` の前、読むのは `done.wait()` の後なので、同時には触らない
final class Box: @unchecked Sendable {
    var value: ExitStatus = .exited(1)
}
