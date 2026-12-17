import Foundation
import Testing

@testable import HuiDaemon
@testable import HuiServer

private func roundTrip(_ report: ProgramStatusReport) throws -> ProgramStatusReport? {
    let reports = try VTTerminal(cols: 20, rows: 4, scrollbackLines: 100).write(
        try ProgramStatusSequence.encode(report)
    )
    .reports
    return reports.count == 1 ? reports[0] : nil
}

@Test func encodedReportScansBackToItself() throws {
    let full = ProgramStatusReport(
        state: "blocked", id: nil, kind: "permission", progress: 40, app: "make",
        title: "ビルド", msg: "Allow Bash? yes/no")
    #expect(try roundTrip(full) == full)
    let bare = ProgramStatusReport(state: "clear", id: nil, kind: nil, progress: nil, app: nil, title: nil, msg: nil)
    #expect(try roundTrip(bare) == bare)
}

@Test func encodedBase64HasNoPadding() throws {
    let data = try ProgramStatusSequence.encode(
        ProgramStatusReport(state: "idle", id: nil, kind: nil, progress: nil, app: nil, title: nil, msg: "a"))
    #expect(String(decoding: data, as: UTF8.self) == "\u{1B}]7501;state=idle:msg=YQ\u{1B}\\")
}

@Test func kindAndProgressFollowTheState() throws {
    let working = ProgramStatusReport(
        state: "working", id: nil, kind: "question", progress: 5, app: nil, title: nil, msg: nil)
    #expect(
        try roundTrip(working)
            == ProgramStatusReport(state: "working", id: nil, kind: nil, progress: 5, app: nil, title: nil, msg: nil))
    let idle = ProgramStatusReport(state: "idle", id: nil, kind: nil, progress: 5, app: nil, title: nil, msg: nil)
    #expect(try roundTrip(idle)?.progress == nil)
}

@Test func encodeRejectsValuesTheScannerWouldDrop() throws {
    func report(
        state: String = "idle", kind: String? = nil, progress: Int? = nil, app: String? = nil, title: String? = nil,
        msg: String? = nil
    ) -> ProgramStatusReport {
        ProgramStatusReport(state: state, id: nil, kind: kind, progress: progress, app: app, title: title, msg: msg)
    }
    #expect(throws: ProgramStatusSequenceError.invalidState("busy")) {
        try ProgramStatusSequence.encode(report(state: "busy"))
    }
    #expect(throws: ProgramStatusSequenceError.invalidApp("a b")) {
        try ProgramStatusSequence.encode(report(app: "a b"))
    }
    #expect(throws: ProgramStatusSequenceError.invalidApp(String(repeating: "x", count: 33))) {
        try ProgramStatusSequence.encode(report(app: String(repeating: "x", count: 33)))
    }
    #expect(throws: ProgramStatusSequenceError.invalidKind("other")) {
        try ProgramStatusSequence.encode(report(state: "blocked", kind: "other"))
    }
    #expect(throws: ProgramStatusSequenceError.invalidProgress(101)) {
        try ProgramStatusSequence.encode(report(state: "working", progress: 101))
    }
    #expect(throws: ProgramStatusSequenceError.textTooLong(field: "title", limit: 192)) {
        try ProgramStatusSequence.encode(report(title: String(repeating: "t", count: 193)))
    }
    #expect(try ProgramStatusSequence.encode(report(title: String(repeating: "t", count: 192))).count > 0)
    #expect(throws: ProgramStatusSequenceError.textTooLong(field: "msg", limit: 2048)) {
        try ProgramStatusSequence.encode(report(msg: String(repeating: "m", count: 2049)))
    }
    #expect(throws: ProgramStatusSequenceError.controlCharacter(field: "msg")) {
        try ProgramStatusSequence.encode(report(msg: "a\u{07}b"))
    }
    // 7501 の msg / title は改行も制御文字として断る(scanner の decodeText と同じ)
    #expect(throws: ProgramStatusSequenceError.controlCharacter(field: "title")) {
        try ProgramStatusSequence.encode(report(title: "a\nb"))
    }
}
