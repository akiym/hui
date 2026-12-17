import Foundation

enum WaveFile {
    static func write(to url: URL) throws {
        let sampleCount = 800
        var data = Data()
        data.append(contentsOf: Array("RIFF".utf8))
        data.append(le32(UInt32(36 + sampleCount)))
        data.append(contentsOf: Array("WAVE".utf8))
        data.append(contentsOf: Array("fmt ".utf8))
        data.append(le32(16))
        data.append(le16(1))
        data.append(le16(1))
        data.append(le32(8000))
        data.append(le32(8000))
        data.append(le16(1))
        data.append(le16(8))
        data.append(contentsOf: Array("data".utf8))
        data.append(le32(UInt32(sampleCount)))
        // 8bit PCM は符号なしで 0x80 が無音
        data.append(Data(repeating: 0x80, count: sampleCount))
        try data.write(to: url)
    }

    private static func le32(_ value: UInt32) -> Data {
        withUnsafeBytes(of: value.littleEndian) { Data($0) }
    }

    private static func le16(_ value: UInt16) -> Data {
        withUnsafeBytes(of: value.littleEndian) { Data($0) }
    }
}
