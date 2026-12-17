import Foundation
import HuiCore
import Testing

@testable import HuiServer

#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// 中継 1 本ぶん。input / output をパイプにして run を Thread で回し、output は別スレッドで溜める
final class RelayHarness: @unchecked Sendable {
    let relay: AttachRelay
    private let inputWrite: Int32
    private let inputRead: Int32
    private let outputRead: Int32
    private let outputWrite: Int32
    private let lock = NSLock()
    private var collected = Data()
    private var exitCode: Int32?
    private var reply: AttachedReply?
    private var inputClosed = false
    private var relayThread: Thread!
    private var readerThread: Thread!

    init(socketPath: String, request: AttachRequest) {
        var input: [Int32] = [-1, -1]
        var output: [Int32] = [-1, -1]
        precondition(pipe(&input) == 0 && pipe(&output) == 0)
        // 同じプロセスの server が起こすシェルに継がれると、中継が終わっても output の EOF が来ない
        for fd in input + output { _ = fcntl(fd, F_SETFD, FD_CLOEXEC) }
        inputRead = input[0]
        inputWrite = input[1]
        outputRead = output[0]
        outputWrite = output[1]
        relay = AttachRelay(socketPath: socketPath, request: request, input: inputRead, output: outputWrite)
        relay.onAttached = { [unowned self] reply in lock.withLock { self.reply = reply } }
        relayThread = Thread { [self] in runRelay() }
        readerThread = Thread { [self] in readOutput() }
        readerThread.start()
        relayThread.start()
    }

    private func runRelay() {
        let code = relay.run()
        lock.withLock { exitCode = code }
        // 読み手に EOF を見せる
        close(outputWrite)
    }

    private func readOutput() {
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            let n = read(outputRead, &buffer, buffer.count)
            if n > 0 {
                lock.withLock { collected.append(contentsOf: buffer[0..<n]) }
            } else if n < 0 && errno == EINTR {
                continue
            } else {
                break
            }
        }
    }

    var output: Data { lock.withLock { collected } }
    var text: String { String(decoding: output, as: UTF8.self) }
    var attached: AttachedReply? { lock.withLock { reply } }
    var code: Int32? { lock.withLock { exitCode } }
    var finished: Bool { relayThread.isFinished && readerThread.isFinished }

    func type(_ string: String) {
        let bytes = Array(string.utf8)
        var offset = 0
        while offset < bytes.count {
            let n = bytes[offset...].withUnsafeBytes { write(inputWrite, $0.baseAddress, $0.count) }
            if n > 0 { offset += n } else if errno != EINTR { return }
        }
    }

    func closeInput() {
        lock.withLock {
            guard !inputClosed else { return }
            inputClosed = true
            close(inputWrite)
        }
    }

    func waitForAttach() async throws -> AttachedReply {
        try await waitUntil("attached") { attached != nil || code != nil }
        return try #require(attached, "relay ended without attaching (code \(String(describing: code)))")
    }

    func waitForOutput(_ needle: String, seconds: Double = 10) async throws {
        do {
            try await waitUntil(seconds: seconds, "output containing \(needle.debugDescription)") {
                text.contains(needle)
            }
        } catch {
            throw WaitTimeout(
                what: "output containing \(needle.debugDescription); got \(text.suffix(400).debugDescription)")
        }
    }

    func waitForExit() async throws -> Int32 {
        try await waitUntil("relay exits") { finished }
        return try #require(code)
    }

    /// テストの成否にかかわらず呼ぶ。server が止まった後なら run は必ず返る
    func tearDown() async {
        closeInput()
        try? await waitUntil("relay teardown") { finished }
        if finished {
            close(inputRead)
            close(outputRead)
        }
    }
}

func occurrences(of needle: [UInt8], in data: Data) -> Int {
    let bytes = [UInt8](data)
    guard bytes.count >= needle.count else { return 0 }
    return (0...(bytes.count - needle.count)).filter { bytes[$0..<($0 + needle.count)].elementsEqual(needle) }.count
}
