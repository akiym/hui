import Foundation

#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

// シグナルハンドラはキャプチャできないので、起こす先の fd をグローバルに置く
nonisolated(unsafe) private var relayWakeFD: Int32 = -1
nonisolated(unsafe) private var relayWinchPending: sig_atomic_t = 0
nonisolated(unsafe) private var relayHangupPending: sig_atomic_t = 0

private func handleRelaySignal(_ signal: Int32) {
    let saved = errno
    if signal == SIGWINCH { relayWinchPending = 1 } else { relayHangupPending = 1 }
    var byte: UInt8 = 1
    _ = write(relayWakeFD, &byte, 1)
    errno = saved
}

/// libghostty の PTY(input / output)と huid のペインの間で bytes を中継する。
/// `run` を呼んだスレッドだけが状態に触る。別スレッドから来るのは `sendResize` だけで、`lock` と wake の pipe を通す。
/// `onAttached` は `run` の前に入れておく
public final class AttachRelay: @unchecked Sendable {
    public static let connectRetryInterval: Duration = .milliseconds(100)
    public static let connectTimeout: Duration = .seconds(2)
    static let disconnectedMessage = "[hui: session server disconnected]\r\n"

    private let socketPath: String
    private let request: AttachRequest
    private let input: Int32
    private let output: Int32
    private var wakeRead: Int32 = -1
    private var wakeWrite: Int32 = -1
    private let lock = NSLock()
    private var injectedResize: ResizeRequest?

    public var onAttached: ((AttachedReply) -> Void)?

    /// input / output は中継の端末側の fd(本番は 0 / 1、テストはパイプ)。input が tty なら cfmakeraw にする
    public init(socketPath: String, request: AttachRequest, input: Int32 = 0, output: Int32 = 1) {
        self.socketPath = socketPath
        self.request = request
        self.input = input
        self.output = output
        var fds: [Int32] = [-1, -1]
        if pipe(&fds) == 0 {
            wakeRead = fds[0]
            wakeWrite = fds[1]
            for fd in fds {
                UnixSocket.setCloseOnExec(fd)
                UnixSocket.setNonBlocking(fd)
            }
        }
    }

    deinit {
        if wakeRead >= 0 { UnixSocket.closeFD(wakeRead) }
        if wakeWrite >= 0 { UnixSocket.closeFD(wakeWrite) }
    }

    /// SIGWINCH が来たときと同じく resize を送らせる(テスト用)
    func sendResize(cols: UInt16, rows: UInt16) {
        lock.withLock { injectedResize = ResizeRequest(cols: cols, rows: rows) }
        var byte: UInt8 = 1
        _ = write(wakeWrite, &byte, 1)
    }

    /// 繋いで attach を送り、input→input フレーム / output フレーム→output / SIGWINCH→resize を回す。
    /// exited が来たら status.relayExitCode、socket が切れたら output に "[hui: session server disconnected]\r\n" を書いて 1、
    /// input が EOF なら 0 を返す。繋がらなければ 1
    public func run() -> Int32 {
        guard wakeRead >= 0 else { return 1 }
        let restoreTerminal = makeRaw()
        defer { restoreTerminal() }
        let restoreSignals = installSignalHandlers()
        defer { restoreSignals() }

        var attach = request
        if let size = terminalSize() {
            attach.cols = size.cols
            attach.rows = size.rows
        }
        guard let socket = connect() else {
            log("hui-attach: could not connect to \(socketPath)")
            return 1
        }
        defer { UnixSocket.closeFD(socket) }
        guard let frame = try? Frame(.attach, json: attach), UnixSocket.sendAll(socket, frame.encoded) else {
            return disconnected()
        }
        return pump(socket)
    }

    private func connect() -> Int32? {
        let deadline = ContinuousClock.now.advanced(by: Self.connectTimeout)
        while true {
            let (fd, _) = UnixSocket.connect(path: socketPath)
            if fd >= 0 { return fd }
            guard ContinuousClock.now.advanced(by: Self.connectRetryInterval) <= deadline else { return nil }
            let (seconds, attoseconds) = Self.connectRetryInterval.components
            Thread.sleep(forTimeInterval: Double(seconds) + Double(attoseconds) / 1e18)
        }
    }

    private func pump(_ socket: Int32) -> Int32 {
        var decoder = FrameDecoder()
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            var fds = [
                pollfd(fd: wakeRead, events: Int16(POLLIN), revents: 0),
                pollfd(fd: socket, events: Int16(POLLIN), revents: 0),
                pollfd(fd: input, events: Int16(POLLIN), revents: 0),
            ]
            let ready = poll(&fds, nfds_t(fds.count), -1)
            if ready < 0 {
                if errno == EINTR { continue }
                return 1
            }
            // 同時に立ったときは resize を先に送る。直後の入力がそのサイズを前提にしていることがある
            if fds[0].revents != 0 {
                drainWake()
                if relayHangupPending != 0 { return 0 }
                if let resize = pendingResize() {
                    guard let frame = try? Frame(.resize, json: resize), UnixSocket.sendAll(socket, frame.encoded)
                    else {
                        return disconnected()
                    }
                }
            }
            if fds[1].revents != 0 {
                let n = UnixSocket.read(socket, &buffer)
                if n > 0 {
                    buffer.withUnsafeBytes { decoder.append(UnsafeRawBufferPointer(rebasing: $0[0..<n])) }
                    do {
                        while let frame = try decoder.next() {
                            if let code = handle(frame) { return code }
                        }
                    } catch {
                        return disconnected()
                    }
                } else if n == 0 || (errno != EINTR && errno != EAGAIN) {
                    return disconnected()
                }
            }
            if fds[2].revents != 0 {
                let n = UnixSocket.read(input, &buffer)
                if n > 0 {
                    guard UnixSocket.sendAll(socket, Frame(.input, payload: Data(buffer[0..<n])).encoded) else {
                        return disconnected()
                    }
                } else if n == 0 || (errno != EINTR && errno != EAGAIN) {
                    // 端末側が閉じた(hui がペインを閉じた)。huid のペインは残す
                    return 0
                }
            }
        }
    }

    /// 終わるなら終了コードを返す
    private func handle(_ frame: Frame) -> Int32? {
        switch frame.kind {
        case .output:
            guard writeAll(frame.payload) else { return 0 }
            return nil
        case .attached:
            if let reply = try? frame.decode(AttachedReply.self) {
                onAttached?(reply)
            }
            return nil
        case .exited:
            guard let message = try? frame.decode(ExitedMessage.self) else { return 1 }
            return message.status.relayExitCode
        default:
            return nil
        }
    }

    private func disconnected() -> Int32 {
        _ = writeAll(Data(Self.disconnectedMessage.utf8))
        return 1
    }

    private func writeAll(_ data: Data) -> Bool {
        data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return true }
            var offset = 0
            while offset < raw.count {
                let n = write(output, base + offset, raw.count - offset)
                if n > 0 {
                    offset += n
                } else if n < 0 && errno == EINTR {
                    continue
                } else if n < 0 && (errno == EAGAIN || errno == EWOULDBLOCK) {
                    var entry = pollfd(fd: output, events: Int16(POLLOUT), revents: 0)
                    _ = poll(&entry, 1, -1)
                } else {
                    return false
                }
            }
            return true
        }
    }

    private func drainWake() {
        var buffer = [UInt8](repeating: 0, count: 64)
        while UnixSocket.read(wakeRead, &buffer) > 0 {}
    }

    private func pendingResize() -> ResizeRequest? {
        if let injected = lock.withLock({ () -> ResizeRequest? in
            defer { injectedResize = nil }
            return injectedResize
        }) {
            return injected
        }
        guard relayWinchPending != 0 else { return nil }
        relayWinchPending = 0
        return terminalSize().map { ResizeRequest(cols: $0.cols, rows: $0.rows) }
    }

    private func terminalSize() -> (cols: UInt16, rows: UInt16)? {
        guard isatty(input) != 0 else { return nil }
        var ws = winsize()
        guard ioctl(input, UInt(TIOCGWINSZ), &ws) == 0, ws.ws_col > 0, ws.ws_row > 0 else { return nil }
        return (ws.ws_col, ws.ws_row)
    }

    /// 端末の設定を戻す関数を返す。echo も改行変換も huid 側の PTY がやるので、こちらは素通しにする
    private func makeRaw() -> () -> Void {
        guard isatty(input) != 0 else { return {} }
        var original = termios()
        guard tcgetattr(input, &original) == 0 else { return {} }
        var raw = original
        cfmakeraw(&raw)
        guard tcsetattr(input, TCSANOW, &raw) == 0 else { return {} }
        let fd = input
        return { _ = tcsetattr(fd, TCSANOW, &original) }
    }

    private func installSignalHandlers() -> () -> Void {
        relayWinchPending = 0
        relayHangupPending = 0
        relayWakeFD = wakeWrite
        let oldWinch = signal(SIGWINCH, handleRelaySignal)
        let oldHup = signal(SIGHUP, handleRelaySignal)
        let oldPipe = signal(SIGPIPE, SIG_IGN)
        let wake = wakeWrite
        return {
            // 同じプロセスで別の中継が後から入れ替えていたら、その中継の設定を残す
            guard relayWakeFD == wake else { return }
            signal(SIGWINCH, oldWinch)
            signal(SIGHUP, oldHup)
            signal(SIGPIPE, oldPipe)
            relayWakeFD = -1
        }
    }
}
