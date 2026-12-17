import Foundation
import Testing

@testable import HuiServer

@Test func encodesTypeLengthPayload() {
    let frame = Frame(.input, payload: Data("hi".utf8))
    #expect([UInt8](frame.encoded) == [18, 0, 0, 0, 2, 0x68, 0x69])
    #expect(frame.kind == .input)
    #expect(Frame(type: 200, payload: Data()).kind == nil)
}

@Test func decodesAcrossSplitChunks() throws {
    var decoder = FrameDecoder()
    let bytes = Frame(.output, payload: Data("abc".utf8)).encoded + Frame(.shutdown).encoded
    decoder.append(bytes.prefix(3))
    #expect(try decoder.next() == nil)
    decoder.append(bytes.dropFirst(3).prefix(3))
    #expect(try decoder.next() == nil)
    decoder.append(bytes.dropFirst(6))
    #expect(try decoder.next() == Frame(.output, payload: Data("abc".utf8)))
    #expect(try decoder.next() == Frame(.shutdown))
    #expect(try decoder.next() == nil)
}

@Test func rejectsOversizedLength() {
    var decoder = FrameDecoder()
    decoder.append(Data([1, 0xFF, 0xFF, 0xFF, 0xFF]))
    #expect(throws: FrameError.oversized(0xFFFF_FFFF)) { try decoder.next() }
}

@Test func decodesManyFramesAndCompacts() throws {
    var decoder = FrameDecoder()
    let payload = Data(repeating: 7, count: 1000)
    for _ in 0..<500 {
        decoder.append(Frame(.output, payload: payload).encoded)
        #expect(try decoder.next() == Frame(.output, payload: payload))
    }
    #expect(try decoder.next() == nil)
}

@Test func builderEncodesLikeFrame() {
    var builder = FrameBuilder(.output)
    #expect(builder.payloadCount == 0)
    #expect(builder.encoded == Frame(.output).encoded)
    Array("ab".utf8).withUnsafeBytes { builder.append($0) }
    Array("c".utf8).withUnsafeBytes { builder.append($0) }
    #expect(builder.payloadCount == 3)
    #expect(builder.encoded == Frame(.output, payload: Data("abc".utf8)).encoded)
}

@Test func builderWritesLengthsOverOneByte() {
    var builder = FrameBuilder(.output)
    let chunk = [UInt8](repeating: 7, count: 70_000)
    chunk.withUnsafeBytes { builder.append($0) }
    chunk.withUnsafeBytes { builder.append($0) }
    #expect(builder.encoded == Frame(.output, payload: Data(repeating: 7, count: 140_000)).encoded)
}

@Test func decoderTakesRawBytes() throws {
    var decoder = FrameDecoder()
    let bytes = [UInt8](Frame(.output, payload: Data("abc".utf8)).encoded)
    bytes.withUnsafeBytes { raw in
        decoder.append(UnsafeRawBufferPointer(rebasing: raw[0..<4]))
        decoder.append(UnsafeRawBufferPointer(rebasing: raw[4...]))
    }
    #expect(try decoder.next() == Frame(.output, payload: Data("abc".utf8)))
    #expect(try decoder.next() == nil)
}
