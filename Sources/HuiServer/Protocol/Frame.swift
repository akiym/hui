import Foundation

public enum FrameType: UInt8, Sendable {
    case hello = 1
    case helloReply = 2
    case list = 3
    case panes = 4
    case kill = 5
    case foreground = 6
    case foregroundReply = 7
    case shutdown = 8
    case paneExited = 9
    case paneStatus = 10
    case paneProcess = 15
    case notify = 11
    case notifyReply = 12
    case notifyEvent = 13
    case watch = 22
    case paneWatch = 23
    /// 頼みに答えられる hui が名乗る。制御接続には huictl もいるので、名乗った接続にだけ頼みを流す
    case spawnListen = 24
    case spawn = 25
    case spawnReply = 26
    case spawnEvent = 27
    case spawnAnswer = 28
    case spawnWithdrawn = 29
    case attach = 16
    case attached = 17
    case input = 18
    case output = 19
    case resize = 20
    case exited = 21
}

public struct Frame: Equatable, Sendable {
    public static let maxPayload = 16 * 1024 * 1024

    public var type: UInt8
    public var payload: Data

    public init(type: UInt8, payload: Data) {
        self.type = type
        self.payload = payload
    }

    public init(_ type: FrameType, payload: Data = Data()) {
        self.init(type: type.rawValue, payload: payload)
    }

    public var kind: FrameType? { FrameType(rawValue: type) }

    public var encoded: Data {
        var data = Data(capacity: Self.headerSize + payload.count)
        data.append(type)
        let length = UInt32(payload.count)
        data.append(contentsOf: [
            UInt8(length >> 24), UInt8((length >> 16) & 0xFF), UInt8((length >> 8) & 0xFF), UInt8(length & 0xFF),
        ])
        data.append(payload)
        return data
    }

    /// 種別 1 バイトと、ビッグエンディアンの payload 長 4 バイト
    static let headerSize = 5
}

/// payload を足しながら送る形を直接組む。PTY の出力を読むたびに Frame にして encoded すると、同じバイトを写す回数も send の回数も増える
public struct FrameBuilder: Sendable {
    /// 今までに足した payload を持つ frame の送る形
    public private(set) var encoded: Data

    public init(_ type: FrameType) {
        encoded = Data([type.rawValue, 0, 0, 0, 0])
    }

    public var payloadCount: Int { encoded.count - Frame.headerSize }

    public mutating func append(_ bytes: UnsafeRawBufferPointer) {
        encoded.append(contentsOf: bytes)
        let length = UInt32(payloadCount)
        encoded[1] = UInt8(length >> 24)
        encoded[2] = UInt8((length >> 16) & 0xFF)
        encoded[3] = UInt8((length >> 8) & 0xFF)
        encoded[4] = UInt8(length & 0xFF)
    }
}

public enum FrameError: Error, Equatable {
    case oversized(UInt32)
}

public struct FrameDecoder: Sendable {
    private var buffer = Data()
    private var offset = 0

    public init() {}

    public mutating func append(_ data: Data) {
        buffer.append(data)
    }

    public mutating func append(_ bytes: UnsafeRawBufferPointer) {
        buffer.append(contentsOf: bytes)
    }

    public mutating func next() throws(FrameError) -> Frame? {
        let header = Frame.headerSize
        guard buffer.count - offset >= header else { return nil }
        let base = buffer.startIndex + offset
        let length = buffer[(base + 1)..<(base + header)].reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
        guard Int(length) <= Frame.maxPayload else { throw .oversized(length) }
        guard buffer.count - offset >= header + Int(length) else { return nil }
        let type = buffer[base]
        let payload = Data(buffer[(base + header)..<(base + header + Int(length))])
        offset += header + Int(length)
        // 読み済みの先頭を捨てないとバッファが伸び続ける。毎回詰めるとコピーが増えるので一定量たまってから
        if offset >= 64 * 1024 || offset == buffer.count {
            buffer.removeSubrange(buffer.startIndex..<(buffer.startIndex + offset))
            offset = 0
        }
        return Frame(type: type, payload: payload)
    }
}
