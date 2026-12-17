import CGhosttyVT
import Foundation
import Testing

@testable import HuiDaemon
@testable import HuiServer

@Test func writesAndReadsTitleAndPwd() throws {
    let t = try VTTerminal(cols: 20, rows: 4, scrollbackLines: 100)
    t.write(Data("hi\u{1b}]2;my title\u{07}\u{1b}]7;file://host/tmp/x\u{1b}\\".utf8))
    #expect(t.title == "my title")
    #expect(t.pwd == "file://host/tmp/x")
}

@Test func resizeChangesSize() throws {
    let t = try VTTerminal(cols: 20, rows: 4, scrollbackLines: 100)
    t.resize(cols: 30, rows: 5)
    #expect(t.size == (cols: 30, rows: 5))
}

private func t() throws -> VTTerminal { try VTTerminal(cols: 20, rows: 4, scrollbackLines: 100) }

private func osc(_ body: String, bel: Bool = false) -> Data {
    Data("\u{1b}]7501;\(body)\(bel ? "\u{07}" : "\u{1b}\\")".utf8)
}

@Test func reportWithAllFields() throws {
    let r = try t().write(
        osc(
            "state=blocked:kind=permission:progress=40:app=claude-code:title=44Ot44Kw44Kk44Oz:msg=QWxsb3cgQmFzaD8=:id=a/b"
        ))
    #expect(
        r.reports == [
            ProgramStatusReport(
                state: "blocked", id: "a/b", kind: "permission", progress: 40,
                app: "claude-code", title: "ログイン", msg: "Allow Bash?")
        ])
    #expect(r.replies.isEmpty)
}

@Test func kindAndProgressOnlyWhereTheStateAllows() throws {
    let r = try t().write(osc("state=done:kind=auth:progress=5"))
    #expect(r.reports == [ProgramStatusReport(state: "done")])
}

@Test func unknownKindIsAbsent() throws {
    #expect(try t().write(osc("state=blocked:kind=nope")).reports == [ProgramStatusReport(state: "blocked")])
}

@Test func badStateDiscardsTheReport() throws {
    #expect(try t().write(osc("state=sleeping")).reports.isEmpty)
}

@Test func clearIsAReport() throws {
    #expect(try t().write(osc("state=clear")).reports == [ProgramStatusReport(state: "clear")])
}

@Test func progressOutsideZeroToHundredIsAbsent() throws {
    #expect(try t().write(osc("state=working:progress=101")).reports == [ProgramStatusReport(state: "working")])
}

@Test func reportSplitAcrossWrites() throws {
    let term = try t()
    var reports: [ProgramStatusReport] = []
    for byte in osc("state=working:app=x") { reports += term.write(Data([byte])).reports }
    #expect(reports == [ProgramStatusReport(state: "working", app: "x")])
}

@Test func queryIsAnsweredWithEitherTerminator() throws {
    let body = "\u{1b}]7501;?:states=idle,working,done,blocked,error:kinds=permission,question,auth"
    #expect(try t().write(Data("\u{1b}]7501;?\u{07}".utf8)).replies == Data((body + "\u{07}").utf8))
    #expect(try t().write(Data("\u{1b}]7501;?\u{1b}\\".utf8)).replies == Data((body + "\u{1b}\\").utf8))
}

@Test func onlyStatusRepliesAreReturned() throws {
    let r = try t().write(Data("\u{1b}[c\u{1b}[5n\u{1b}[6n\u{1b}]11;?\u{07}\u{1b}]7501;?\u{07}".utf8))
    #expect(r.replies.starts(with: Data("\u{1b}]7501;?".utf8)))
    #expect(r.replies.range(of: Data("\u{1b}[".utf8)) == nil)
}

@Test func severalReportsInOneWriteKeepTheirOrder() throws {
    let r = try t().write(osc("state=working") + osc("state=blocked", bel: true) + osc("state=done"))
    #expect(r.reports.map(\.state) == ["working", "blocked", "done"])
}

private func writeEightLines(_ t: VTTerminal) {
    for i in 0..<8 { t.write(Data("line \(i)\r\n".utf8)) }
}

private func count(_ needle: String, in data: Data) -> Int {
    let n = Data(needle.utf8)
    var found = 0
    var start = data.startIndex
    while let r = data.range(of: n, in: start..<data.endIndex) {
        found += 1
        start = r.upperBound
    }
    return found
}

@Test func replayRestoresScrollbackAndModes() throws {
    let a = try VTTerminal(cols: 20, rows: 4, scrollbackLines: 100)
    writeEightLines(a)
    a.write(Data("\u{1b}[?2004h\u{1b}[?1006h\u{1b}[>1u$ ".utf8))
    let out = a.replay()
    let b = try VTTerminal(cols: 20, rows: 4, scrollbackLines: 100)
    b.write(out)
    #expect(b.plainText() == a.plainText())
    #expect(b.replay() == out)
    #expect(out.range(of: Data("line 0".utf8)) != nil)
}

@Test func replayKeepsSoftWrapSoTheLineReflows() throws {
    let a = try VTTerminal(cols: 20, rows: 6, scrollbackLines: 100)
    a.write(Data(String(repeating: "X", count: 30).utf8))
    a.write(Data("\u{1b}[AY\u{1b}[B\r\n$ ".utf8))
    let b = try VTTerminal(cols: 20, rows: 6, scrollbackLines: 100)
    b.write(a.replay())
    b.resize(cols: 50, rows: 6)
    #expect(b.plainText().contains(String(repeating: "X", count: 10) + "Y" + String(repeating: "X", count: 19)))
}

@Test func replayInAltScreenKeepsPrimary() throws {
    let a = try VTTerminal(cols: 20, rows: 4, scrollbackLines: 100)
    writeEightLines(a)
    a.write(Data("\u{1b}[?1049hALT SCREEN".utf8))
    let out = a.replay()
    let b = try VTTerminal(cols: 20, rows: 4, scrollbackLines: 100)
    b.write(out)
    #expect(b.replay() == a.replay())
    #expect(b.isAlternateScreen)

    let line0 = try #require(out.range(of: Data("line 0".utf8)))
    let enterAlt = try #require(out.range(of: Data("\u{1b}[?1049h".utf8)))
    let alt = try #require(out.range(of: Data("ALT SCREEN".utf8)))
    #expect(line0.lowerBound < enterAlt.lowerBound)
    #expect(line0.lowerBound < alt.lowerBound)

    a.write(Data("\u{1b}[?1049l".utf8))
    b.write(Data("\u{1b}[?1049l".utf8))
    #expect(a.plainText() == b.plainText())
    #expect(a.plainText().contains("line 0"))
}

@Test func replayDoesNotChangeTheTerminal() throws {
    let a = try VTTerminal(cols: 20, rows: 4, scrollbackLines: 100)
    writeEightLines(a)
    a.write(Data("\u{1b}[?1049hALT SCREEN".utf8))
    let before = a.plainText()
    _ = a.replay()
    #expect(a.isAlternateScreen)
    #expect(a.plainText() == before)
}

@Test func replayHasNoPaletteOrNUL() throws {
    let a = try VTTerminal(cols: 20, rows: 4, scrollbackLines: 100)
    a.write(Data("hi\u{1b}]2;my title\u{07}\u{1b}]7;file://host/tmp/x\u{1b}\\".utf8))
    let out = a.replay()
    #expect(out.range(of: Data("\u{1b}]4;".utf8)) == nil)
    #expect(!out.contains(0))
    #expect(count("\u{1b}]2;my title\u{1b}\\", in: out) == 1)
    #expect(count("\u{1b}]7;file://host/tmp/x\u{1b}\\", in: out) == 1)
}

@Test func replayHasNoQueriesOrClipboardWrites() throws {
    let a = try VTTerminal(cols: 20, rows: 4, scrollbackLines: 100)
    a.write(Data("\u{1b}[c\u{1b}[5n\u{1b}]7501;?\u{1b}\\\u{1b}]52;c;aGk=\u{1b}\\".utf8))
    let out = a.replay()
    for needle in ["\u{1b}[c", "\u{1b}[5n", "\u{1b}]7501;?", "\u{1b}]52;c;aGk="] {
        #expect(out.range(of: Data(needle.utf8)) == nil, "\(needle.debugDescription)")
    }
}

@Test func replayOfEmptyTerminalIsHarmless() throws {
    let a = try VTTerminal(cols: 20, rows: 4, scrollbackLines: 100)
    let b = try VTTerminal(cols: 20, rows: 4, scrollbackLines: 100)
    b.write(a.replay())
    #expect(b.plainText().isEmpty)
}

private func writeNumberedLines(_ t: VTTerminal, _ n: Int) {
    var all = ""
    for i in 0..<n { all += "line \(i)\r\n" }
    t.write(Data(all.utf8))
}

@Test func scrollbackKeepsWellOverOnePage() throws {
    let t = try VTTerminal(cols: 80, rows: 24, scrollbackLines: 10_000)
    writeNumberedLines(t, 3_000)
    let text = t.plainText()
    #expect(text.hasPrefix("line 0\n"))
    #expect(text.contains("line 2999"))
}

@Test func smallScrollbackDropsEarlyLines() throws {
    let t = try VTTerminal(cols: 80, rows: 24, scrollbackLines: 100)
    writeNumberedLines(t, 3_000)
    let text = t.plainText()
    #expect(!text.contains("line 0\n"))
    #expect(text.contains("line 2999"))
}

@Test func continuationIsTheUnfinishedSequence() throws {
    let a = try t()
    #expect(a.continuation().isEmpty)
    a.write(Data("abc\u{1b}[38;5;1".utf8))
    #expect(a.continuation() == Data("\u{1b}[38;5;1".utf8))
    a.write(Data("2mx".utf8))
    #expect(a.continuation().isEmpty)
    a.write(Data([0x61, 0xe3, 0x83]))
    #expect(a.continuation() == Data([0xe3, 0x83]))
}

@Test func replayInAltScreenKeepsPrimaryWhileASequenceIsUnfinished() throws {
    let a = try VTTerminal(cols: 20, rows: 4, scrollbackLines: 100)
    writeEightLines(a)
    a.write(Data("\u{1b}[?1049hALT SCREEN\u{1b}]2;half".utf8))
    let out = a.replay()
    let line0 = try #require(out.range(of: Data("line 0".utf8)))
    let enterAlt = try #require(out.range(of: Data("\u{1b}[?1049h".utf8)))
    #expect(line0.lowerBound < enterAlt.lowerBound)
    #expect(a.continuation() == Data("\u{1b}]2;half".utf8))
}

// 以下は vt 1.1.0 の 7501 の境界を固定する。自前のパーサと違うのは RIS と、ST にならない ESC で切れた列の扱い

private func reports(_ s: String) throws -> [ProgramStatusReport] { try t().write(Data(s.utf8)).reports }

@Test func idIsValidatedAndABadIdDiscardsTheReport() throws {
    let a32 = String(repeating: "a", count: 32)
    #expect(try reports("\u{1b}]7501;state=working:id=deploy/us-east\u{1b}\\").map(\.id) == ["deploy/us-east"])
    #expect(try reports("\u{1b}]7501;state=clear:id=\(a32)\u{1b}\\").map(\.id) == [a32])
    for id in ["a//b", "a@b", a32 + "a", "a/b/c/d/e/f/g/h/i"] {
        #expect(try reports("\u{1b}]7501;state=clear:id=\(id)\u{1b}\\").isEmpty, "id=\(id)")
    }
    // 後ろの正しい id で救うと、id 付きの clear が根の記録の clear になってしまう
    #expect(try reports("\u{1b}]7501;state=clear:id=a//b:id=a\u{1b}\\").isEmpty)
}

@Test func appTitleAndMsgLimitsDiscardJustOverTheLimit() throws {
    let x = { (n: Int) in Data(repeating: UInt8(ascii: "x"), count: n).base64EncodedString() }
    #expect(try reports("\u{1b}]7501;state=idle:app=\(String(repeating: "a", count: 32))\u{1b}\\").count == 1)
    #expect(try reports("\u{1b}]7501;state=idle:app=\(String(repeating: "a", count: 33))\u{1b}\\").isEmpty)
    #expect(try reports("\u{1b}]7501;state=idle:app=a/b\u{1b}\\") == [ProgramStatusReport(state: "idle")])
    #expect(try reports("\u{1b}]7501;state=idle:title=\(x(192))\u{1b}\\").first?.title?.utf8.count == 192)
    #expect(try reports("\u{1b}]7501;state=idle:title=\(x(193))\u{1b}\\").isEmpty)
    #expect(try reports("\u{1b}]7501;state=idle:msg=\(x(2048))\u{1b}\\").first?.msg?.utf8.count == 2048)
    #expect(try reports("\u{1b}]7501;state=idle:msg=\(x(2049))\u{1b}\\").isEmpty)
}

@Test func invalidBase64OrUnsafeTextDiscardsTheReport() throws {
    for field in ["title=a", "msg=QR", "msg=YQpi", "msg=/w=="] {
        #expect(try reports("\u{1b}]7501;state=idle:\(field)\u{1b}\\").isEmpty, "\(field)")
    }
    // 値の文字種の外は飛ばすだけで、報告は残る
    #expect(try reports("\u{1b}]7501;state=idle:title=@@@@\u{1b}\\") == [ProgramStatusReport(state: "idle")])
}

@Test func resetReportsARootClear() throws {
    #expect(try reports("\u{1b}]7501;state=working\u{1b}\\\u{1b}c").map(\.state) == ["working", "clear"])
    #expect(try reports("\u{1b}c") == [ProgramStatusReport(state: "clear")])
}

@Test func sequenceCutShortByANonSTEscapeIsProcessed() throws {
    #expect(try reports("\u{1b}]7501;state=idle\u{1b}]7501;state=working\u{07}").map(\.state) == ["idle", "working"])
    #expect(try reports("\u{1b}]7501;state=idle\u{1b}[31m").map(\.state) == ["idle"])
    #expect(try !t().write(Data("\u{1b}]7501;?\u{1b}[31m\u{07}".utf8)).replies.isEmpty)
    // CAN / SUB は今までどおり列を捨てる
    #expect(try reports("\u{1b}]7501;state=idle\u{18}\u{1b}\\").isEmpty)
    #expect(try reports("\u{1b}]7501;state=idle\u{1a}\u{1b}\\").isEmpty)
}

private func shellSession(_ t: VTTerminal) {
    t.write(
        Data(
            "\u{1b}]133;A\u{07}\u{1b}[32m$\u{1b}[0m \u{1b}]133;B\u{07}ls -l\r\n\u{1b}]133;C\u{07}out1\r\nout2 \u{1b}[1mbold\u{1b}[0m\r\n\u{1b}]133;D;0\u{07}"
                .utf8))
    t.write(
        Data(
            "\u{1b}]133;A\u{07}\u{1b}[32m$\u{1b}[0m \u{1b}]133;B\u{07}echo hi\r\n\u{1b}]133;C\u{07}hi\r\n\u{1b}]133;D;0\u{07}"
                .utf8))
    t.write(Data("\u{1b}]133;A\u{07}\u{1b}[32m$\u{1b}[0m \u{1b}]133;B\u{07}".utf8))
}

private func replayed(_ a: VTTerminal) throws -> VTTerminal {
    let size = a.size
    let b = try VTTerminal(cols: size.cols, rows: size.rows, scrollbackLines: 100)
    b.write(a.replay())
    return b
}

@Test func replayRestoresCommandOutputSelection() throws {
    let a = try VTTerminal(cols: 30, rows: 6, scrollbackLines: 100)
    shellSession(a)
    let b = try replayed(a)
    #expect(a.selectedOutput(row: 1, column: 1) == "out1\nout2 bold")
    #expect(b.selectedOutput(row: 1, column: 1) == "out1\nout2 bold")
    #expect(a.selectedOutput(row: 4, column: 0) == "hi")
    #expect(b.selectedOutput(row: 4, column: 0) == "hi")
    #expect(b.selectedOutput(row: 0, column: 3) == a.selectedOutput(row: 0, column: 3))
}

@Test func replayRestoresMarksForScrolledBackCommands() throws {
    let a = try VTTerminal(cols: 30, rows: 4, scrollbackLines: 100)
    for _ in 0..<3 { shellSession(a) }
    let b = try replayed(a)
    #expect(a.plainText().hasPrefix("$ ls -l\nout1\n"))
    #expect(b.plainText() == a.plainText())
    for row in [1, 7, 13] {
        #expect(a.selectedOutput(row: row, column: 1) == "out1\nout2 bold", "row \(row)")
        #expect(b.selectedOutput(row: row, column: 1) == "out1\nout2 bold", "row \(row)")
    }
    for row in [4, 10, 16] {
        #expect(b.selectedOutput(row: row, column: 0) == "hi", "row \(row)")
    }
}

@Test func replayKeepsPromptSpacing() throws {
    let a = try VTTerminal(cols: 30, rows: 6, scrollbackLines: 100)
    shellSession(a)
    let b = try replayed(a)
    #expect(a.plainText().hasPrefix("$ ls -l\n"))
    #expect(b.plainText() == a.plainText())
}

@Test func replayKeepsSoftWrapOfMarkedOutput() throws {
    let a = try VTTerminal(cols: 20, rows: 6, scrollbackLines: 100)
    let long = String(repeating: "Z", count: 50)
    a.write(
        Data(
            "\u{1b}]133;A\u{07}$ \u{1b}]133;B\u{07}cat\r\n\u{1b}]133;C\u{07}\(long)\r\n\u{1b}]133;D;0\u{07}\u{1b}]133;A\u{07}$ \u{1b}]133;B\u{07}"
                .utf8))
    let b = try replayed(a)
    #expect(b.selectedOutput(row: 1, column: 0) == a.selectedOutput(row: 1, column: 0))
    b.resize(cols: 50, rows: 6)
    #expect(b.plainText().components(separatedBy: "\n").contains(long))
}

@Test func replayWithoutMarksIsUnchanged() throws {
    let a = try VTTerminal(cols: 20, rows: 4, scrollbackLines: 100)
    writeEightLines(a)
    a.write(Data("$ ".utf8))
    let out = a.replay()
    #expect(out.range(of: Data("\u{1b}]133;".utf8)) == nil)
    let b = try replayed(a)
    #expect(b.plainText() == a.plainText())
    #expect(b.replay() == out)
}

@Test func replayKeepsInputStateAtPrompt() throws {
    let a = try VTTerminal(cols: 30, rows: 6, scrollbackLines: 100)
    shellSession(a)
    let b = try replayed(a)
    a.write(Data("pwd".utf8))
    b.write(Data("pwd".utf8))
    #expect(a.semanticContent(row: 5, column: 2) == GHOSTTY_CELL_SEMANTIC_INPUT)
    #expect(b.semanticContent(row: 5, column: 2) == GHOSTTY_CELL_SEMANTIC_INPUT)
}

@Test func replayInAltScreenKeepsPrimaryMarks() throws {
    let a = try VTTerminal(cols: 30, rows: 6, scrollbackLines: 100)
    shellSession(a)
    a.write(Data("\u{1b}[?1049hALT".utf8))
    let b = try replayed(a)
    #expect(b.isAlternateScreen)
    a.write(Data("\u{1b}[?1049l".utf8))
    b.write(Data("\u{1b}[?1049l".utf8))
    #expect(a.selectedOutput(row: 1, column: 1) == "out1\nout2 bold")
    #expect(b.selectedOutput(row: 1, column: 1) == "out1\nout2 bold")
}

private func semantics(_ t: VTTerminal, row: Int) -> [GhosttyCellSemanticContent?] {
    (0..<Int(t.size.cols)).map { t.semanticContent(row: row, column: $0) }
}

@Test func replayKeepsRightPromptOnItsLine() throws {
    let a = try VTTerminal(cols: 30, rows: 6, scrollbackLines: 100)
    a.write(
        Data(
            "\u{1b}]133;A\u{07}$ \u{1b}]133;B\u{07}\u{1b}[25G\u{1b}]133;P;k=r\u{07}RIGHT\u{1b}[3G\u{1b}]133;B\u{07}ls\r\n\u{1b}]133;C\u{07}out\r\n"
                .utf8))
    let b = try replayed(a)
    #expect(b.plainText() == a.plainText())
    #expect(semantics(b, row: 0) == semantics(a, row: 0))
    #expect(b.selectedOutput(row: 1, column: 0) == "out")
}

@Test func replayKeepsWideInputBeforeAMark() throws {
    let a = try VTTerminal(cols: 30, rows: 6, scrollbackLines: 100)
    a.write(
        Data(
            "\u{1b}]133;A\u{07}$ \u{1b}]133;B\u{07}echo 日本\u{1b}[25G\u{1b}]133;P;k=r\u{07}RIGHT\u{1b}[11G\u{1b}]133;B\u{07}\r\n\u{1b}]133;C\u{07}日本\r\n"
                .utf8))
    let b = try replayed(a)
    #expect(b.plainText() == a.plainText())
    #expect(semantics(b, row: 0) == semantics(a, row: 0))
    #expect(b.selectedOutput(row: 1, column: 0) == "日本")
}

@Test func replayKeepsPromptStateWhenThePromptIsStillEmpty() throws {
    let a = try VTTerminal(cols: 30, rows: 4, scrollbackLines: 100)
    a.write(
        Data(
            "\u{1b}]133;A\u{07}$ \u{1b}]133;B\u{07}printf x\r\n\u{1b}]133;C\u{07}x\u{1b}]133;D;0\u{07}\u{1b}]133;A\u{07}"
                .utf8))
    let b = try replayed(a)
    #expect(b.plainText() == a.plainText())
    a.write(Data("%".utf8))
    b.write(Data("%".utf8))
    #expect(b.plainText() == a.plainText())
    #expect(a.semanticContent(row: 2, column: 0) == GHOSTTY_CELL_SEMANTIC_PROMPT)
    #expect(b.semanticContent(row: 2, column: 0) == GHOSTTY_CELL_SEMANTIC_PROMPT)
    #expect(b.selectedOutput(row: 1, column: 0) == "x")
}

@Test func replayAfterACommandWithoutOutputContinuesAsOutput() throws {
    let a = try VTTerminal(cols: 30, rows: 4, scrollbackLines: 100)
    a.write(Data("\u{1b}]133;A\u{07}$ \u{1b}]133;B\u{07}true\r\n\u{1b}]133;C\u{07}\u{1b}]133;D;0\u{07}".utf8))
    let b = try replayed(a)
    a.write(Data("late".utf8))
    b.write(Data("late".utf8))
    #expect(a.semanticContent(row: 1, column: 0) == GHOSTTY_CELL_SEMANTIC_OUTPUT)
    #expect(b.semanticContent(row: 1, column: 0) == GHOSTTY_CELL_SEMANTIC_OUTPUT)
}

private func rowFlags(_ t: VTTerminal, rows: Range<Int>) -> [GhosttyRowSemanticPrompt?] {
    rows.map { t.rowSemanticPrompt(row: $0) }
}

@Test func replayOfAppStartedFromThePromptKeepsOutputState() throws {
    let a = try VTTerminal(cols: 30, rows: 6, scrollbackLines: 100)
    a.write(Data("\u{1b}]133;A\u{07}$ \u{1b}]133;B\u{07}vim\r\n\u{1b}]133;C\u{07}\u{1b}[?1049hALT".utf8))
    let b = try replayed(a)
    a.write(Data("Z".utf8))
    b.write(Data("Z".utf8))
    #expect(a.semanticContent(row: 0, column: 3) == GHOSTTY_CELL_SEMANTIC_OUTPUT)
    #expect(b.semanticContent(row: 0, column: 3) == GHOSTTY_CELL_SEMANTIC_OUTPUT)
    a.write(Data("\u{1b}[?1049lY".utf8))
    b.write(Data("\u{1b}[?1049lY".utf8))
    #expect(b.plainText() == a.plainText())
    #expect(a.semanticContent(row: 1, column: 0) == GHOSTTY_CELL_SEMANTIC_OUTPUT)
    #expect(b.semanticContent(row: 1, column: 0) == GHOSTTY_CELL_SEMANTIC_OUTPUT)
}

@Test func replayKeepsContinuationPromptRows() throws {
    let a = try VTTerminal(cols: 30, rows: 6, scrollbackLines: 100)
    a.write(
        Data(
            "\u{1b}]133;A\u{07}$ \u{1b}]133;B\u{07}echo \"a\r\n\u{1b}]133;P;k=s\u{07}> \u{1b}]133;B\u{07}b\"\r\n\u{1b}]133;C\u{07}a\r\nb\r\n\u{1b}]133;D;0\u{07}"
                .utf8))
    a.write(Data("\u{1b}]133;A\u{07}$ \u{1b}]133;B\u{07}".utf8))
    let b = try replayed(a)
    #expect(a.rowSemanticPrompt(row: 1) == GHOSTTY_ROW_SEMANTIC_PROMPT_CONTINUATION)
    #expect(rowFlags(b, rows: 0..<6) == rowFlags(a, rows: 0..<6))
    #expect(semantics(b, row: 1) == semantics(a, row: 1))
    #expect(b.selectedOutput(row: 2, column: 0) == "a\nb")
}

@Test func replayKeepsConsecutiveEmptyPrompts() throws {
    let a = try VTTerminal(cols: 30, rows: 6, scrollbackLines: 100)
    for _ in 0..<3 { a.write(Data("\u{1b}]133;A\u{07}$ \u{1b}]133;B\u{07}\r\n".utf8)) }
    a.write(Data("\u{1b}]133;A\u{07}$ \u{1b}]133;B\u{07}".utf8))
    let b = try replayed(a)
    #expect(rowFlags(a, rows: 0..<4) == Array(repeating: GHOSTTY_ROW_SEMANTIC_PROMPT, count: 4))
    #expect(rowFlags(b, rows: 0..<6) == rowFlags(a, rows: 0..<6))
}

@Test func replayKeepsPromptRowWhenThePromptIsStillEmpty() throws {
    let a = try VTTerminal(cols: 30, rows: 4, scrollbackLines: 100)
    a.write(
        Data(
            "\u{1b}]133;A\u{07}$ \u{1b}]133;B\u{07}printf x\r\n\u{1b}]133;C\u{07}x\u{1b}]133;D;0\u{07}\u{1b}]133;A\u{07}"
                .utf8))
    let b = try replayed(a)
    #expect(rowFlags(b, rows: 0..<4) == rowFlags(a, rows: 0..<4))
}

@Test func replayAfterAResetHasNoStaleMark() throws {
    let a = try VTTerminal(cols: 30, rows: 6, scrollbackLines: 100)
    shellSession(a)
    a.write(Data("\u{1b}cplain".utf8))
    let out = a.replay()
    #expect(out.range(of: Data("\u{1b}]133;".utf8)) == nil)
    let b = try replayed(a)
    a.write(Data("x".utf8))
    b.write(Data("x".utf8))
    #expect(b.semanticContent(row: 0, column: 5) == a.semanticContent(row: 0, column: 5))
}

// macOS の libghostty は中継を login 経由で起動するので、繋ぎ直した先の端末には huid を通らない "Last login" が先に書かれている
@Test func replayOverwritesWhateverTheReceiverAlreadyShows() throws {
    let a = try VTTerminal(cols: 40, rows: 6, scrollbackLines: 100)
    a.write(Data("\u{1b}]133;A\u{07}% \u{1b}]133;B\u{07}ls\u{1b}[20C[~] 9:00\r\n\u{1b}]133;C\u{07}out\r\n".utf8))
    let b = try VTTerminal(cols: 40, rows: 6, scrollbackLines: 100)
    b.write(Data("Last login: Sun Nov  8 09:12:47 on ttys064\r\n".utf8))
    b.write(a.replay())
    #expect(b.plainText() == a.plainText())
}

@Test func shellEventsComeFromCommandStartAndEndOnly() throws {
    let r = try t().write(
        Data(
            "\u{1b}]133;A\u{07}$ \u{1b}]133;B\u{07}ls\r\n\u{1b}]133;C\u{07}out\r\n\u{1b}]133;P;k=i\u{07}\u{1b}]133;B\u{07}\u{1b}]133;D;3\u{07}"
                .utf8))
    #expect(r.shellEvents == [.commandStart, .commandEnd(exitCode: 3)])
}

@Test func shellEventsReadBashAndBareForms() throws {
    let r = try t().write(
        Data("\u{1b}]133;C;\u{07}\u{1b}]133;D;0;aid=123\u{07}\u{1b}]133;C\u{07}\u{1b}]133;D\u{07}".utf8))
    #expect(r.shellEvents == [.commandStart, .commandEnd(exitCode: 0), .commandStart, .commandEnd(exitCode: nil)])
}

@Test func shellEventsAreClearedBetweenWrites() throws {
    let term = try t()
    _ = term.write(Data("\u{1b}]133;C\u{07}".utf8))
    #expect(term.write(Data("x".utf8)).shellEvents.isEmpty)
}

// formatter は末尾の空行を出さないので、スクロールバックがあると受け手の画面がずれ、カーソルが過去の出力の上に来ていた
@Test func replayKeepsCursorWhenBlankRowsFollowItAndScrollbackExists() throws {
    let a = try VTTerminal(cols: 20, rows: 6, scrollbackLines: 100)
    for i in 1...10 { a.write(Data("line\(i)\r\n".utf8)) }
    a.write(Data("\u{1b}[2;1H\u{1b}[J$ ".utf8))
    let b = try replayed(a)
    #expect(b.cursor == a.cursor)
    a.write(Data("X".utf8))
    b.write(Data("X".utf8))
    #expect(b.plainText() == a.plainText())
}

@Test func replayKeepsCursorOnAClearedScreenWithScrollback() throws {
    let a = try VTTerminal(cols: 20, rows: 6, scrollbackLines: 100)
    for i in 1...10 { a.write(Data("line\(i)\r\n".utf8)) }
    a.write(Data("\u{1b}[H\u{1b}[2J".utf8))
    let b = try replayed(a)
    #expect(b.cursor == a.cursor)
    a.write(Data("X".utf8))
    b.write(Data("X".utf8))
    #expect(b.plainText() == a.plainText())
}

@Test func replayKeepsCursorAndMarksAtAPromptWithBlankRowsBelow() throws {
    let a = try VTTerminal(cols: 20, rows: 6, scrollbackLines: 100)
    for i in 1...10 { a.write(Data("line\(i)\r\n".utf8)) }
    a.write(Data("\u{1b}[H\u{1b}[2J\u{1b}]133;A\u{07}$ \u{1b}]133;B\u{07}ec".utf8))
    let b = try replayed(a)
    #expect(b.cursor == a.cursor)
    #expect(rowFlags(b, rows: 0..<12) == rowFlags(a, rows: 0..<12))
    a.write(Data("ho".utf8))
    b.write(Data("ho".utf8))
    #expect(b.plainText() == a.plainText())
    for row in 0..<12 { #expect(semantics(b, row: row) == semantics(a, row: row)) }
}

@Test func replayInAltScreenKeepsPrimaryCursorWithBlankRowsBelow() throws {
    let a = try VTTerminal(cols: 20, rows: 6, scrollbackLines: 100)
    for i in 1...10 { a.write(Data("line\(i)\r\n".utf8)) }
    a.write(Data("\u{1b}[2;1H\u{1b}[J$ \u{1b}[?1049halt".utf8))
    let b = try replayed(a)
    a.write(Data("\u{1b}[?1049lX".utf8))
    b.write(Data("\u{1b}[?1049lX".utf8))
    #expect(b.cursor == a.cursor)
    #expect(b.plainText() == a.plainText())
}

@Test func zeroSizedTerminalThrowsInsteadOfCrashing() {
    #expect(throws: VTTerminalError.self) { try VTTerminal(cols: 0, rows: 4, scrollbackLines: 100) }
    #expect(throws: VTTerminalError.self) { try VTTerminal(cols: 20, rows: 0, scrollbackLines: 100) }
}
