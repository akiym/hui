import Foundation
import HuiCore
import Testing

@testable import hui

@Suite struct ConfigPathsTests {
    private let home = URL(fileURLWithPath: "/Users/someone", isDirectory: true)

    @Test func defaultsToDotConfigUnderHome() {
        let paths = ConfigPaths.resolve(environment: [:], homeDirectory: home)
        #expect(paths.configDirectory.path == "/Users/someone/.config/hui")
        #expect(paths.configFile.path == "/Users/someone/.config/hui/config.toml")
        #expect(!paths.isIsolated)
        #expect(paths.ghosttyConfigFile == nil)
        #expect(paths.stateFile.path == "/Users/someone/.local/state/hui/session.json")
        #expect(paths.server.socket.path == "/Users/someone/.local/state/hui/huid.sock")
    }

    @Test func emptyTestRootIsNotIsolation() {
        let paths = ConfigPaths.resolve(environment: ["HUI_TEST_ROOT": ""], homeDirectory: home)
        #expect(!paths.isIsolated)
        #expect(paths.configDirectory.path == "/Users/someone/.config/hui")
    }

    @Test func testRootIsolatesEverything() {
        let paths = ConfigPaths.resolve(environment: ["HUI_TEST_ROOT": "/tmp/hui-abc"], homeDirectory: home)
        #expect(paths.isIsolated)
        #expect(paths.configDirectory.path == "/tmp/hui-abc/config")
        #expect(paths.configFile.path == "/tmp/hui-abc/config/config.toml")
        #expect(paths.ghosttyConfigFile?.path == "/tmp/hui-abc/ghostty/config")
        #expect(paths.stateFile.path == "/tmp/hui-abc/state/session.json")
        #expect(paths.server.socket.path == "/tmp/hui-abc/state/huid.sock")
    }

    @Test func missingFileLoadsDefaultWithoutError() throws {
        let directory = try shortTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let (config, error) = ConfigPaths.load(file: directory.appending(path: "config.toml"))
        #expect(config == .default)
        #expect(error == nil)
    }

    @Test func invalidTOMLLoadsDefaultWithError() throws {
        let directory = try shortTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appending(path: "config.toml")
        try Data("[keys\n".utf8).write(to: file)
        let (config, error) = ConfigPaths.load(file: file)
        #expect(config == .default)
        guard case .toml(_)? = error else {
            Issue.record("expected .toml error, got \(String(describing: error))")
            return
        }
    }

    @Test func validTOMLIsLoaded() throws {
        let directory = try shortTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appending(path: "config.toml")
        try Data("[sound]\nenabled = true\npath = \"ding.wav\"\n".utf8).write(to: file)
        let (config, error) = ConfigPaths.load(file: file)
        #expect(error == nil)
        #expect(config.sound == SoundConfig(enabled: true, path: "ding.wav"))
    }

    @Test func configFileInDirectory() {
        #expect(ConfigPaths.configFile(in: home).path == "/Users/someone/config.toml")
    }

    @Test func alertLineFoldsNewlines() {
        #expect(ConfigPaths.alertLine(title: "T", message: "a\nb\r\nc") == "alert: T: a b c")
    }
}
