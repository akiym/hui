// Ghostty v1.4.0 macos/Sources/Ghostty/Ghostty.Config.swift から移植(MIT)
import Foundation
import GhosttyKit
import os

enum GhosttyConfig {
    private static let logger = Logger(category: "ghostty")

    /// hui 自身の CLI 引数は Ghostty の設定として解釈させないため `ghostty_config_load_cli_args` は呼ばない
    static func load(extraFile: URL?) -> ghostty_config_t? {
        guard let cfg = ghostty_config_new() else {
            logger.critical("ghostty_config_new failed")
            return nil
        }

        ghostty_config_load_default_files(cfg)
        ghostty_config_load_recursive_files(cfg)
        // テストが利用者の Ghostty 設定(XDG と Application Support の両方が常に読まれる)を上書きするための最後の 1 枚
        if let extraFile, FileManager.default.fileExists(atPath: extraFile.path) {
            ghostty_config_load_file(cfg, extraFile.path)
        }
        ghostty_config_finalize(cfg)

        let diagsCount = ghostty_config_diagnostics_count(cfg)
        if diagsCount > 0 {
            logger.warning("config error: \(diagsCount, privacy: .public) configuration errors")
            for i in 0..<diagsCount {
                let diag = ghostty_config_get_diagnostic(cfg, i)
                guard let message = diag.message else { continue }
                logger.warning("config error: \(String(cString: message), privacy: .public)")
            }
        }

        return cfg
    }
}
