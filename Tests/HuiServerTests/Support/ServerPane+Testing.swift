import Foundation

@testable import HuiDaemon

extension ServerPane {
    /// huid と同じく、PTY と同じ大きさの端末を持つペイン。
    convenience init(
        host: PaneHost, scrollbackLines: Int, helperName: String,
        resolveName: @escaping (pid_t) -> String? = ProcessName.of
    ) throws {
        let size = host.size
        self.init(
            host: host, terminal: try VTTerminal(cols: size.cols, rows: size.rows, scrollbackLines: scrollbackLines),
            helperName: helperName, resolveName: resolveName)
    }
}

extension ServerPane {
    @discardableResult
    func record(_ bytes: Data) -> PaneRecord {
        bytes.withUnsafeBytes { record($0) }
    }
}
