import AVFoundation
import HuiCore
import os

private let logger = Logger(category: "sound")

@MainActor
final class SoundPlayer {
    private let players: [SoundEvent: AVAudioPlayer]

    /// 鳴らせる場面が 1 つも無ければ nil。読めないファイルはログに出してその場面だけ無音にする
    init?(config: SoundConfig, configDirectory: URL) {
        guard config.enabled else { return nil }
        var players: [SoundEvent: AVAudioPlayer] = [:]
        var loaded: [String: AVAudioPlayer] = [:]
        for event in SoundEvent.allCases {
            guard let path = config.path(for: event) else { continue }
            if let player = loaded[path] {
                players[event] = player
                continue
            }
            let expanded = (path as NSString).expandingTildeInPath
            let url =
                expanded.hasPrefix("/")
                ? URL(fileURLWithPath: expanded)
                : configDirectory.appendingPathComponent(expanded)
            do {
                let player = try AVAudioPlayer(contentsOf: url)
                player.prepareToPlay()
                loaded[path] = player
                players[event] = player
            } catch {
                logger.error(
                    "failed to load sound \(url.path, privacy: .public): \(String(describing: error), privacy: .public)"
                )
            }
        }
        guard !players.isEmpty else { return nil }
        self.players = players
    }

    func play(_ event: SoundEvent) {
        guard let player = players[event] else { return }
        player.currentTime = 0
        player.play()
    }

    func canPlay(_ event: SoundEvent) -> Bool { players[event] != nil }
}
