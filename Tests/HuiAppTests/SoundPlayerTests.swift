import Foundation
import HuiCore
import Testing

@testable import hui

@MainActor
@Suite struct SoundPlayerTests {
    @Test func disabledIsNil() throws {
        let directory = try shortTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        #expect(SoundPlayer(config: SoundConfig(enabled: false, path: "x.wav"), configDirectory: directory) == nil)
    }

    @Test func missingPathIsNil() throws {
        let directory = try shortTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        #expect(SoundPlayer(config: SoundConfig(enabled: true, path: nil), configDirectory: directory) == nil)
    }

    @Test func missingFileIsNil() throws {
        let directory = try shortTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        #expect(SoundPlayer(config: SoundConfig(enabled: true, path: "nope.wav"), configDirectory: directory) == nil)
    }

    @Test func relativePathResolvesAgainstConfigDirectory() throws {
        let directory = try shortTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        try WaveFile.write(to: directory.appending(path: "ding.wav"))
        #expect(SoundPlayer(config: SoundConfig(enabled: true, path: "ding.wav"), configDirectory: directory) != nil)
    }

    @Test func absolutePathIsUsedAsIs() throws {
        let directory = try shortTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appending(path: "ding.wav")
        try WaveFile.write(to: file)
        let other = try shortTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: other) }
        #expect(SoundPlayer(config: SoundConfig(enabled: true, path: file.path), configDirectory: other) != nil)
    }

    @Test func eventPathOverridesDefaultAndFallsBack() throws {
        let directory = try shortTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        try WaveFile.write(to: directory.appending(path: "ding.wav"))
        try WaveFile.write(to: directory.appending(path: "ping.wav"))
        let player = try #require(
            SoundPlayer(
                config: SoundConfig(enabled: true, path: "ding.wav", blockedPath: "ping.wav"),
                configDirectory: directory))
        #expect(player.canPlay(.blocked) && player.canPlay(.done))
    }

    @Test func unreadableEventFileSilencesOnlyThatEvent() throws {
        let directory = try shortTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        try WaveFile.write(to: directory.appending(path: "ding.wav"))
        let player = try #require(
            SoundPlayer(
                config: SoundConfig(enabled: true, path: "ding.wav", blockedPath: "nope.wav"),
                configDirectory: directory))
        #expect(!player.canPlay(.blocked) && player.canPlay(.done))
    }

    @Test func onlyOneEventConfiguredIsEnough() throws {
        let directory = try shortTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        try WaveFile.write(to: directory.appending(path: "ding.wav"))
        let player = try #require(
            SoundPlayer(config: SoundConfig(enabled: true, path: nil, donePath: "ding.wav"), configDirectory: directory)
        )
        #expect(!player.canPlay(.blocked) && player.canPlay(.done))
    }
}
