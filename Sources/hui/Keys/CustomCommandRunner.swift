import Foundation
import os

private let logger = Logger(category: "command")

enum CustomCommandRunner {
    static func run(_ command: String, cwd: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-lc", command]
        var environment = ProcessInfo.processInfo.environment
        environment["HUI_ACTIVE_PANE_CWD"] = cwd
        // herdr 向けに書かれた既存のスクリプトをそのまま使えるようにする
        environment["HERDR_ACTIVE_PANE_CWD"] = cwd
        process.environment = environment
        process.currentDirectoryURL = URL(fileURLWithPath: cwd, isDirectory: true)
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            logger.error("failed to run custom command: \(String(describing: error), privacy: .public)")
        }
    }
}
