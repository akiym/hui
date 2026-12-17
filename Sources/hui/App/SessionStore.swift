import Foundation
import HuiCore
import os

private let logger = Logger(category: "session-store")

/// 読めない状態ファイルで起動を妨げないよう、失敗はログに残すだけにする。
struct SessionStore {
    let file: URL

    func load() -> SessionSnapshot? {
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        do {
            return try SessionSnapshot.decode(try Data(contentsOf: file))
        } catch {
            logger.error(
                "failed to load session from \(file.path, privacy: .public): \(String(describing: error), privacy: .public)"
            )
            return nil
        }
    }

    func save(_ snapshot: SessionSnapshot) {
        do {
            let directory = file.deletingLastPathComponent()
            try FileManager.default.createDirectory(
                at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            // huid の socket と同じディレクトリ。既にあると attributes が効かないのでそろえ直す
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
            try snapshot.encoded().write(to: file, options: .atomic)
            // atomic な書き込みは umask 任せの新しいファイルに置き換えるので、書くたびに絞る
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        } catch {
            logger.error(
                "failed to save session to \(file.path, privacy: .public): \(String(describing: error), privacy: .public)"
            )
        }
    }
}
