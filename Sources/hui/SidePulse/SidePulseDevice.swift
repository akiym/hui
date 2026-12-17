import Darwin
import Foundation

enum SidePulseDeviceError: Error, Equatable {
    case notFound
    case denied(Int32)
    case io(Int32)

    fileprivate init(errno code: Int32) {
        switch code {
        case ENOENT: self = .notFound
        case EPERM, EACCES, EROFS: self = .denied(code)
        default: self = .io(code)
        }
    }
}

/// 書き込みは main actor で行うので protocol ごと MainActor に置き、テストの fake も素のクラスで済ませる
@MainActor
protocol SidePulseDeviceIO {
    /// 見つかったボリュームのディレクトリ(LEDS.LED の親)。無ければ nil
    func discover(configuredPath: String?) -> URL?
    func write(_ program: String, to volume: URL) throws(SidePulseDeviceError)
    func keepAlive(_ volume: URL) throws(SidePulseDeviceError)
}

struct SidePulseDevice: SidePulseDeviceIO {
    static let programFile = "LEDS.LED"
    static let statusFile = "STATUS.TXT"
    static let keepAliveFile = "keepalive"

    private let volumesRoot: URL

    init(volumesRoot: URL = URL(fileURLWithPath: "/Volumes", isDirectory: true)) {
        self.volumesRoot = volumesRoot
    }

    func discover(configuredPath: String?) -> URL? {
        if let configuredPath {
            let url = URL(fileURLWithPath: configuredPath, isDirectory: true)
            return hasProgramFile(url) ? url : nil
        }
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: volumesRoot.path) else { return nil }
        for name in names.sorted() {
            let normalized = name.filter { $0.isLetter || $0.isNumber }.lowercased()
            guard normalized.contains("sidepulse") else { continue }
            let url = volumesRoot.appending(path: name, directoryHint: .isDirectory)
            if hasProgramFile(url) { return url }
        }
        return nil
    }

    func write(_ program: String, to volume: URL) throws(SidePulseDeviceError) {
        // firmware はこのファイルのセクタへの書き込みを見ているので、新しいファイルを作って rename しても反映されない
        let path = volume.appending(path: Self.programFile).path
        // O_TRUNC は開いた時点で切り詰めるので、通常ファイルだと確かめてから ftruncate する
        let fd = open(path, O_WRONLY | Self.untrustedOpenFlags)
        guard fd >= 0 else { throw SidePulseDeviceError(errno: errno) }
        var failure: Int32?
        if !Self.isRegularFile(fd) {
            failure = ELOOP
        } else if ftruncate(fd, 0) != 0 {
            failure = errno
        }
        let bytes = Array(program.utf8)
        var offset = 0
        while failure == nil, offset < bytes.count {
            let written = bytes[offset...].withUnsafeBytes { Darwin.write(fd, $0.baseAddress, $0.count) }
            if written < 0 {
                if errno == EINTR { continue }
                failure = errno
                break
            }
            offset += written
        }
        if failure == nil, fsync(fd) != 0 { failure = errno }
        if close(fd) != 0, failure == nil { failure = errno }
        if let failure { throw SidePulseDeviceError(errno: failure) }
    }

    func keepAlive(_ volume: URL) throws(SidePulseDeviceError) {
        let statusPath = volume.appending(path: Self.statusFile).path
        let fd = open(statusPath, O_RDONLY | Self.untrustedOpenFlags)
        if fd >= 0 {
            // ページキャッシュに当たると SD リーダーに I/O が届かず、3 分で電源が落ちる
            _ = fcntl(fd, F_NOCACHE, 1)
            var buffer = [UInt8](repeating: 0, count: 512)
            let count = read(fd, &buffer, buffer.count)
            let failure = count < 0 ? errno : nil
            close(fd)
            if let failure { throw SidePulseDeviceError(errno: failure) }
            return
        }
        guard errno == ENOENT else { throw SidePulseDeviceError(errno: errno) }

        let touchPath = volume.appending(path: Self.keepAliveFile).path
        let touchFd = open(touchPath, O_WRONLY | O_CREAT | Self.untrustedOpenFlags, 0o644)
        guard touchFd >= 0 else { throw SidePulseDeviceError(errno: errno) }
        let failure = futimens(touchFd, nil) != 0 ? errno : nil
        close(touchFd)
        if let failure { throw SidePulseDeviceError(errno: failure) }
    }

    /// ボリューム名は誰でも付けられ、ディスクイメージなら中に symlink や FIFO を置ける。symlink はたどらず
    /// (たどると hui がボリュームの外のファイルを書き換える)、FIFO を開いて main スレッドを止めもしない
    private static let untrustedOpenFlags = O_NOFOLLOW | O_NONBLOCK

    private static func isRegularFile(_ fd: Int32) -> Bool {
        var info = stat()
        return fstat(fd, &info) == 0 && info.st_mode & S_IFMT == S_IFREG
    }

    private func hasProgramFile(_ volume: URL) -> Bool {
        var info = stat()
        if lstat(volume.appending(path: Self.programFile).path, &info) == 0 {
            // symlink を置いただけの偽のボリュームを選ぶと、後ろにある本物まで探しに行かなくなる
            return info.st_mode & S_IFMT == S_IFREG
        }
        let code = errno
        // TCC に拒否されたボリュームは lstat も EPERM になるので、「無い」ではなく「有るが開けない」として write の .denied に流す
        return code == EPERM || code == EACCES
    }
}
