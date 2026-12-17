import Foundation
import HuiServer

/// surface のコマンドを hui-attach にして huid のペインへ繋ぐための情報
struct SurfaceAttachment {
    var client: ServerClient
    var socket: URL
    var attachExecutable: URL

    static func attachExecutable(besides executable: URL) -> URL {
        executable.deletingLastPathComponent().appendingPathComponent("hui-attach", isDirectory: false)
    }
}
