import Foundation
import HuiCore
import HuiServer

struct ConfigPaths: Equatable, Sendable {
    static let testRootVariable = ServerPaths.testRootVariable

    var configDirectory: URL
    var isIsolated: Bool
    var ghosttyConfigFile: URL?
    var stateFile: URL
    var server: ServerPaths

    var configFile: URL {
        Self.configFile(in: configDirectory)
    }

    static func configFile(in directory: URL) -> URL {
        directory.appendingPathComponent("config.toml", isDirectory: false)
    }

    static func resolve(environment: [String: String], homeDirectory: URL) -> ConfigPaths {
        // 状態ファイルは huid の socket と同じディレクトリに置く
        let server = ServerPaths.resolve(environment: environment, homeDirectory: homeDirectory)
        let stateFile = server.directory.appendingPathComponent("session.json", isDirectory: false)
        if let root = environment[testRootVariable], !root.isEmpty {
            let rootURL = URL(fileURLWithPath: root, isDirectory: true)
            return ConfigPaths(
                configDirectory: rootURL.appendingPathComponent("config", isDirectory: true),
                isIsolated: true,
                ghosttyConfigFile:
                    rootURL
                    .appendingPathComponent("ghostty", isDirectory: true)
                    .appendingPathComponent("config", isDirectory: false),
                stateFile: stateFile,
                server: server
            )
        }
        return ConfigPaths(
            configDirectory:
                homeDirectory
                .appendingPathComponent(".config", isDirectory: true)
                .appendingPathComponent("hui", isDirectory: true),
            isIsolated: false,
            ghosttyConfigFile: nil,
            stateFile: stateFile,
            server: server
        )
    }

    static var current: ConfigPaths {
        resolve(
            environment: ProcessInfo.processInfo.environment,
            homeDirectory: FileManager.default.homeDirectoryForCurrentUser
        )
    }

    /// 読めない・解釈できない設定でも起動はできるよう、エラー時も既定値を返し、エラーは呼び出し側で表示する。
    static func load(file: URL) -> (Config, ConfigError?) {
        guard FileManager.default.fileExists(atPath: file.path) else {
            return (.default, nil)
        }
        let text: String
        do {
            text = try String(contentsOf: file, encoding: .utf8)
        } catch {
            return (.default, .toml("cannot read \(file.path): \(error.localizedDescription)"))
        }
        do {
            return (try ConfigLoader.load(toml: text), nil)
        } catch {
            return (.default, error)
        }
    }

    static func alertLine(title: String, message: String) -> String {
        let folded =
            message
            .split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
            .joined(separator: " ")
        return "alert: \(title): \(folded)"
    }
}
