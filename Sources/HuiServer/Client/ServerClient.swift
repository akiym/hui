import Foundation

#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

public enum ServerClientError: Error, Equatable {
    case connectionFailed(Int32)
    case protocolMismatch(server: UInt32)
    case disconnected
    case timeout
}

public final class ServerClient: Sendable {
    static let shutdownTimeout: Duration = .seconds(5)
    static let helloTimeout: Duration = .seconds(2)

    public let serverVersion: String
    public let serverPID: Int32
    private let channel: ClientChannel

    public var onPaneExited: (@Sendable (PaneExitedEvent) -> Void)? {
        get { channel.onPaneExited }
        set { channel.onPaneExited = newValue }
    }

    public var onPaneStatus: (@Sendable (PaneStatusEvent) -> Void)? {
        get { channel.onPaneStatus }
        set { channel.onPaneStatus = newValue }
    }

    public var onPaneProcess: (@Sendable (PaneProcessEvent) -> Void)? {
        get { channel.onPaneProcess }
        set { channel.onPaneProcess = newValue }
    }

    public var onPaneWatch: (@Sendable (PaneWatchEvent) -> Void)? {
        get { channel.onPaneWatch }
        set { channel.onPaneWatch = newValue }
    }

    public var onNotify: (@Sendable (NotifyEvent) -> Void)? {
        get { channel.onNotify }
        set { channel.onNotify = newValue }
    }

    public var onSpawn: (@Sendable (SpawnRequest) -> Void)? {
        get { channel.onSpawn }
        set { channel.onSpawn = newValue }
    }

    public var onSpawnAnswer: (@Sendable (SpawnAnswer) -> Void)? {
        get { channel.onSpawnAnswer }
        set { channel.onSpawnAnswer = newValue }
    }

    public var onSpawnWithdrawn: (@Sendable (SpawnWithdrawnEvent) -> Void)? {
        get { channel.onSpawnWithdrawn }
        set { channel.onSpawnWithdrawn = newValue }
    }

    public var onDisconnect: (@Sendable () -> Void)? {
        get { channel.onDisconnect }
        set { channel.onDisconnect = newValue }
    }

    private init(channel: ClientChannel, reply: HelloReply) {
        self.channel = channel
        serverVersion = reply.version
        serverPID = reply.pid
    }

    deinit { channel.close() }

    public static func connect(socketPath: String, client: String, callbackQueue: DispatchQueue = .main) async throws
        -> ServerClient
    {
        try await connect(
            socketPath: socketPath, client: client, protocolVersion: ProtocolVersion.current,
            callbackQueue: callbackQueue)
    }

    static func connect(
        socketPath: String, client: String, protocolVersion: UInt32,
        callbackQueue: DispatchQueue = .main
    ) async throws -> ServerClient {
        let (fd, error) = UnixSocket.connect(path: socketPath)
        guard fd >= 0 else { throw ServerClientError.connectionFailed(error) }
        let channel = ClientChannel(fd: fd, callbackQueue: callbackQueue)
        channel.start()
        // 止まった huid(SIGSTOP など)は accept 待ちの接続を受け付けたまま返事をしないので、hui の起動が永遠に止まる
        let race = HelloRace()
        DispatchQueue.global().asyncAfter(deadline: .now() + helloTimeout.timeInterval) {
            if race.expire() { channel.close() }
        }
        do {
            let hello = HelloRequest(protocolVersion: protocolVersion, client: client)
            let reply = try await channel.request(try Frame(.hello, json: hello), expecting: .helloReply).decode(
                HelloReply.self)
            guard race.finish() else { throw ServerClientError.timeout }
            guard reply.protocolVersion == protocolVersion else {
                throw ServerClientError.protocolMismatch(server: reply.protocolVersion)
            }
            return ServerClient(channel: channel, reply: reply)
        } catch {
            channel.close()
            if !race.finish() { throw ServerClientError.timeout }
            throw error
        }
    }

    public func list() async throws -> [PaneInfo] {
        try await channel.request(Frame(.list), expecting: .panes).decode(PaneListReply.self).panes
    }

    public func kill(_ pane: UUID) async throws {
        try await channel.send(try Frame(.kill, json: KillRequest(pane: pane)))
    }

    public func watch(_ pane: UUID, _ on: Bool) async throws {
        try await channel.send(try Frame(.watch, json: WatchRequest(pane: pane, watch: on)))
    }

    public func foregroundPID(of pane: UUID) async throws -> pid_t {
        try await channel.request(
            try Frame(.foreground, json: ForegroundRequest(pane: pane)), expecting: .foregroundReply
        )
        .decode(ForegroundReply.self).pid
    }

    public func notify(_ request: NotifyRequest) async throws -> NotifyReply {
        try await channel.request(try Frame(.notify, json: request), expecting: .notifyReply).decode(NotifyReply.self)
    }

    /// これ以降、ワーカーを起こす頼みが onSpawn に届く
    public func listenForSpawns() async throws {
        try await channel.send(Frame(.spawnListen))
    }

    /// 返るのは huid が受け付けたかだけ。人の答えは onSpawnAnswer に届く
    public func spawn(_ request: SpawnRequest) async throws -> SpawnReply {
        try await channel.request(try Frame(.spawn, json: request), expecting: .spawnReply).decode(SpawnReply.self)
    }

    public func answerSpawn(_ answer: SpawnAnswer) async throws {
        try await channel.send(try Frame(.spawnAnswer, json: answer))
    }

    /// 返事は無く、サーバが全ペインを片付けて接続を閉じたら完了。自分で頼んだ切断なので onDisconnect は呼ばない
    public func shutdown() async throws {
        try await channel.shutdown(timeout: Self.shutdownTimeout)
    }

    public func close() {
        channel.close()
    }

    public static func shutdownIfRunning(socketPath: String, timeout: Duration = .seconds(5)) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            DispatchQueue.global().async {
                sendBareShutdown(socketPath: socketPath, timeout: timeout)
                continuation.resume()
            }
        }
    }

    private static func sendBareShutdown(socketPath: String, timeout: Duration) {
        let (fd, _) = UnixSocket.connect(path: socketPath)
        guard fd >= 0 else { return }
        defer { UnixSocket.closeFD(fd) }
        guard UnixSocket.sendAll(fd, Frame(.shutdown).encoded) else { return }
        let deadline = ContinuousClock.now.advanced(by: timeout)
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let remaining = ContinuousClock.now.duration(to: deadline)
            guard remaining > .zero else { return }
            var entry = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let millis = Int32(
                clamping: remaining.components.seconds * 1000 + remaining.components.attoseconds / 1_000_000_000_000_000
                    + 1)
            let ready = poll(&entry, 1, millis)
            if ready < 0 && errno == EINTR { continue }
            guard ready > 0 else { return }
            let n = UnixSocket.read(fd, &buffer)
            if n < 0 && errno == EINTR { continue }
            if n <= 0 { return }
        }
    }
}

/// ソケット 1 本と読み取りスレッド。応答は要求の順に来るので、待っている continuation を FIFO で対応付ける
/// 可変の状態は `lock` 越しにだけ触る(`loggedUnknownFrame` だけは読み取りスレッド専用)
final class ClientChannel: @unchecked Sendable {
    private let fd: Int32
    private let callbackQueue: DispatchQueue
    private let lock = NSLock()
    private let gate = RequestGate()

    private var pending: [CheckedContinuation<Frame, Error>] = []
    private var closeWaiters: [UUID: CheckedContinuation<Void, Error>] = [:]
    private var disconnected = false
    private var fdClosed = false
    /// close() か、応答待ちの shutdown() による切断。相手から切られたときだけ onDisconnect を呼ぶ
    private var closedByUser = false
    private var shutdownInFlight = false
    private var paneExitedHandler: (@Sendable (PaneExitedEvent) -> Void)?
    private var paneStatusHandler: (@Sendable (PaneStatusEvent) -> Void)?
    private var paneProcessHandler: (@Sendable (PaneProcessEvent) -> Void)?
    private var paneWatchHandler: (@Sendable (PaneWatchEvent) -> Void)?
    private var notifyHandler: (@Sendable (NotifyEvent) -> Void)?
    private var spawnHandler: (@Sendable (SpawnRequest) -> Void)?
    private var spawnAnswerHandler: (@Sendable (SpawnAnswer) -> Void)?
    private var spawnWithdrawnHandler: (@Sendable (SpawnWithdrawnEvent) -> Void)?
    private var disconnectHandler: (@Sendable () -> Void)?
    /// 読み取りスレッドからしか触らない
    private var loggedUnknownFrame = false

    var onPaneExited: (@Sendable (PaneExitedEvent) -> Void)? {
        get { lock.withLock { paneExitedHandler } }
        set { lock.withLock { paneExitedHandler = newValue } }
    }

    var onPaneStatus: (@Sendable (PaneStatusEvent) -> Void)? {
        get { lock.withLock { paneStatusHandler } }
        set { lock.withLock { paneStatusHandler = newValue } }
    }

    var onPaneProcess: (@Sendable (PaneProcessEvent) -> Void)? {
        get { lock.withLock { paneProcessHandler } }
        set { lock.withLock { paneProcessHandler = newValue } }
    }

    var onPaneWatch: (@Sendable (PaneWatchEvent) -> Void)? {
        get { lock.withLock { paneWatchHandler } }
        set { lock.withLock { paneWatchHandler = newValue } }
    }

    var onNotify: (@Sendable (NotifyEvent) -> Void)? {
        get { lock.withLock { notifyHandler } }
        set { lock.withLock { notifyHandler = newValue } }
    }

    var onSpawn: (@Sendable (SpawnRequest) -> Void)? {
        get { lock.withLock { spawnHandler } }
        set { lock.withLock { spawnHandler = newValue } }
    }

    var onSpawnAnswer: (@Sendable (SpawnAnswer) -> Void)? {
        get { lock.withLock { spawnAnswerHandler } }
        set { lock.withLock { spawnAnswerHandler = newValue } }
    }

    var onSpawnWithdrawn: (@Sendable (SpawnWithdrawnEvent) -> Void)? {
        get { lock.withLock { spawnWithdrawnHandler } }
        set { lock.withLock { spawnWithdrawnHandler = newValue } }
    }

    var onDisconnect: (@Sendable () -> Void)? {
        get { lock.withLock { disconnectHandler } }
        set { lock.withLock { disconnectHandler = newValue } }
    }

    init(fd: Int32, callbackQueue: DispatchQueue) {
        self.fd = fd
        self.callbackQueue = callbackQueue
    }

    func start() {
        let thread = Thread { [self] in readLoop() }
        thread.name = "hui.ServerClient.reader"
        thread.start()
    }

    func request(_ frame: Frame, expecting type: FrameType) async throws -> Frame {
        await gate.acquire()
        defer { gate.release() }
        let reply = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Frame, Error>) in
            lock.lock()
            guard !disconnected else {
                lock.unlock()
                continuation.resume(throwing: ServerClientError.disconnected)
                return
            }
            pending.append(continuation)
            lock.unlock()
            write(frame)
        }
        guard reply.kind == type else {
            close()
            throw ServerClientError.disconnected
        }
        return reply
    }

    func send(_ frame: Frame) async throws {
        await gate.acquire()
        defer { gate.release() }
        guard !lock.withLock({ disconnected }) else { throw ServerClientError.disconnected }
        guard write(frame) else { throw ServerClientError.disconnected }
    }

    func shutdown(timeout: Duration) async throws {
        await gate.acquire()
        defer { gate.release() }
        let id = UUID()
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            lock.lock()
            guard !disconnected else {
                lock.unlock()
                continuation.resume()
                return
            }
            shutdownInFlight = true
            closeWaiters[id] = continuation
            lock.unlock()
            write(Frame(.shutdown))
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout.timeInterval) { [self] in
                lock.lock()
                let waiter = closeWaiters.removeValue(forKey: id)
                if waiter != nil { shutdownInFlight = false }
                lock.unlock()
                waiter?.resume(throwing: ServerClientError.timeout)
            }
        }
    }

    /// 読み取りスレッドを止めるだけで、fd を閉じるのは読み取りスレッド。ここで閉じると番号が再利用され、別の fd を読みかねない
    func close() {
        lock.lock()
        closedByUser = true
        if !fdClosed { _ = shutdownSocket(fd) }
        lock.unlock()
    }

    /// 書けなければ接続を落とし、待っている要求は読み取りスレッドが disconnected で失敗させる
    @discardableResult
    private func write(_ frame: Frame) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !fdClosed else { return false }
        if UnixSocket.sendAll(fd, frame.encoded) { return true }
        _ = shutdownSocket(fd)
        return false
    }

    private func readLoop() {
        var decoder = FrameDecoder()
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        reading: while true {
            let n = UnixSocket.read(fd, &buffer)
            if n < 0 && errno == EINTR { continue }
            guard n > 0 else { break }
            buffer.withUnsafeBytes { decoder.append(UnsafeRawBufferPointer(rebasing: $0[0..<n])) }
            do {
                while let frame = try decoder.next() { dispatch(frame) }
            } catch {
                break reading
            }
        }
        finish()
    }

    private func dispatch(_ frame: Frame) {
        // 新しい huid が足した通知を、待っている要求への返事と取り違えない
        guard frame.kind != nil else {
            if !loggedUnknownFrame {
                loggedUnknownFrame = true
                log("hui: ignoring unknown frame type \(frame.type) from huid")
            }
            return
        }
        switch frame.kind {
        case .paneExited: deliver(frame, to: onPaneExited)
        case .paneStatus: deliver(frame, to: onPaneStatus)
        case .paneProcess: deliver(frame, to: onPaneProcess)
        case .paneWatch: deliver(frame, to: onPaneWatch)
        case .notifyEvent: deliver(frame, to: onNotify)
        case .spawnEvent: deliver(frame, to: onSpawn)
        case .spawnAnswer: deliver(frame, to: onSpawnAnswer)
        case .spawnWithdrawn: deliver(frame, to: onSpawnWithdrawn)
        default:
            lock.lock()
            let continuation = pending.isEmpty ? nil : pending.removeFirst()
            lock.unlock()
            continuation?.resume(returning: frame)
        }
    }

    private func deliver<Event: Decodable & Sendable>(_ frame: Frame, to handler: (@Sendable (Event) -> Void)?) {
        guard let handler, let event = try? frame.decode(Event.self) else { return }
        callbackQueue.async { handler(event) }
    }

    private func finish() {
        lock.lock()
        disconnected = true
        fdClosed = true
        UnixSocket.closeFD(fd)
        let failed = pending
        pending.removeAll()
        let waiters = Array(closeWaiters.values)
        closeWaiters.removeAll()
        let handler = closedByUser || shutdownInFlight ? nil : disconnectHandler
        lock.unlock()
        for continuation in failed { continuation.resume(throwing: ServerClientError.disconnected) }
        for waiter in waiters { waiter.resume() }
        if let handler { callbackQueue.async { handler() } }
    }
}

/// hello の返事と期限切れのどちらが先だったかを 1 度だけ決める
/// 状態は `lock` 越しにだけ触る
private final class HelloRace: @unchecked Sendable {
    private let lock = NSLock()
    private var settled = false
    private var expired = false

    /// 期限切れが勝ったら true
    func expire() -> Bool {
        lock.withLock {
            guard !settled else { return false }
            settled = true
            expired = true
            return true
        }
    }

    /// 返事が勝った(期限切れになっていない)なら true
    func finish() -> Bool {
        lock.withLock {
            settled = true
            return !expired
        }
    }
}

/// 要求を 1 本ずつ通す。応答に ID が無いので、線上で要求が重なると対応付けを誤る
/// 状態は `lock` 越しにだけ触る
final class RequestGate: @unchecked Sendable {
    private let lock = NSLock()
    private var busy = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func acquire() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            lock.lock()
            if busy {
                waiters.append(continuation)
                lock.unlock()
            } else {
                busy = true
                lock.unlock()
                continuation.resume()
            }
        }
    }

    func release() {
        lock.lock()
        if waiters.isEmpty {
            busy = false
            lock.unlock()
        } else {
            let next = waiters.removeFirst()
            lock.unlock()
            next.resume()
        }
    }
}

private func shutdownSocket(_ fd: Int32) -> Int32 {
    #if canImport(Darwin)
    Darwin.shutdown(fd, SHUT_RDWR)
    #else
    Glibc.shutdown(fd, Int32(SHUT_RDWR))
    #endif
}

extension Duration {
    fileprivate var timeInterval: TimeInterval {
        let (seconds, attoseconds) = components
        return TimeInterval(seconds) + TimeInterval(attoseconds) / 1e18
    }
}
