import CGhosttyVT
import Foundation
import HuiServer

struct VTWriteResult: Equatable {
    var reports: [ProgramStatusReport]
    /// PTY に書くべき OSC 7501 の問い合わせへの応答だけ。DA や DSR など他の返事は含まない
    var replies: Data
    /// その `write` の中で起きた順
    var shellEvents: [ShellEvent]
}

/// vt のコールバックが `write` の最中に同期で呼ばれて溜める先
private final class Collector {
    var reports: [ProgramStatusReport] = []
    var replies = Data()
    /// write をまたいで端末の寿命で持つ。繋ぎ直しの時点でカーソルがどの区別にいるかを再生に足すため
    var lastSemanticPrompt: GhosttyTerminalSemanticPrompt?
    /// OSC 133 を一度でも受けたか。受けていない端末のセルには区別が付いていないので、再生で全セルを読まずに済む
    var sawSemanticPrompt = false
    var shellEvents: [ShellEvent] = []
}

private let statusQueryPrefix = Data("\u{1b}]7501;?".utf8)

struct VTTerminalError: Error, CustomStringConvertible {
    let description: String
}

/// libghostty-vt の端末 1 つ。スレッドセーフではないので、呼び出し側が 1 つのキューから触ること。
final class VTTerminal {
    let handle: GhosttyTerminal
    private let collector = Collector()

    /// これより長い途中のシーケンス(大きな OSC 52 など)は続きを再現できず、繋ぎ直した直後の出力が文字として出うる
    static let maxContinuationBytes = 64 * 1024

    /// 0 桁・0 行やメモリ不足では作れない。全ペインを抱える huid を落とさないよう、呼び出し側がそのペインだけを諦める
    init(cols: UInt16, rows: UInt16, scrollbackLines: Int) throws(VTTerminalError) {
        var handle: GhosttyTerminal?
        guard ghostty_terminal_new(nil, &handle, cols, rows) == GHOSTTY_SUCCESS, let handle else {
            throw VTTerminalError(description: "could not create a \(cols)x\(rows) terminal")
        }
        self.handle = handle
        var lines = scrollbackLines
        try Self.set(handle, GHOSTTY_TERMINAL_OPT_SCROLLBACK_MAX_LINES, &lines)
        // 既定の 10,000 バイトは行数より先に効き、スクロールバックが 1 ページぶん(数百行)で切れる。上限は行数だけで決める
        var bytes = UInt.max
        try Self.set(handle, GHOSTTY_TERMINAL_OPT_SCROLLBACK_MAX_BYTES, &bytes)
        var continuationBytes = Self.maxContinuationBytes
        try Self.set(handle, GHOSTTY_TERMINAL_OPT_CONTINUATION_MAX_BYTES, &continuationBytes)

        // collector は self が持つので、handle を free するまで生きている
        try Self.set(handle, GHOSTTY_TERMINAL_OPT_USERDATA, Unmanaged.passUnretained(collector).toOpaque())
        let writePty: GhosttyTerminalWritePtyFn = { _, userdata, data, len in
            guard let userdata, let data else { return }
            let bytes = Data(bytes: data, count: len)
            // 返事は 7501 のものだけ PTY に返す。DA や DSR などの返事は今まで huid が書いていないので、増やすと端末の入力に知らない返事が混ざる
            guard bytes.starts(with: statusQueryPrefix) else { return }
            Unmanaged<Collector>.fromOpaque(userdata).takeUnretainedValue().replies.append(bytes)
        }
        try Self.set(handle, GHOSTTY_TERMINAL_OPT_WRITE_PTY, unsafeBitCast(writePty, to: UnsafeRawPointer.self))
        let programStatus: GhosttyTerminalProgramStatusFn = { _, userdata, report in
            guard let userdata, let report else { return }
            Unmanaged<Collector>.fromOpaque(userdata).takeUnretainedValue().reports.append(
                VTTerminal.convert(report.pointee))
        }
        try Self.set(
            handle, GHOSTTY_TERMINAL_OPT_PROGRAM_STATUS, unsafeBitCast(programStatus, to: UnsafeRawPointer.self))
        let semanticPrompt: GhosttyTerminalSemanticPromptFn = { _, userdata, event in
            guard let userdata, let event else { return }
            // 文字列はコールバックの間しか有効でないので、使う 2 つ以外は捨てる
            var kept = GhosttyTerminalSemanticPrompt()
            kept.kind = event.pointee.kind
            kept.prompt_kind = event.pointee.prompt_kind
            let collector = Unmanaged<Collector>.fromOpaque(userdata).takeUnretainedValue()
            collector.lastSemanticPrompt = kept
            collector.sawSemanticPrompt = true
            // PROMPT_START / INPUT_START は出来事にしない。zsh の vared や中の fish がコマンドの途中でもプロンプトの印を出す
            switch event.pointee.kind {
            case GHOSTTY_SEMANTIC_PROMPT_OUTPUT_START:
                collector.shellEvents.append(.commandStart)
            case GHOSTTY_SEMANTIC_PROMPT_COMMAND_END:
                collector.shellEvents.append(
                    .commandEnd(exitCode: event.pointee.has_exit_code ? event.pointee.exit_code : nil))
            default:
                break
            }
        }
        try Self.set(
            handle, GHOSTTY_TERMINAL_OPT_SEMANTIC_PROMPT, unsafeBitCast(semanticPrompt, to: UnsafeRawPointer.self))
        // RIS の後のカーソルは output に戻っているので、それより前の出来事で印を足さない
        let reset: GhosttyTerminalResetFn = { _, userdata in
            guard let userdata else { return }
            Unmanaged<Collector>.fromOpaque(userdata).takeUnretainedValue().lastSemanticPrompt = nil
        }
        try Self.set(handle, GHOSTTY_TERMINAL_OPT_RESET, unsafeBitCast(reset, to: UnsafeRawPointer.self))
    }

    private static func set(
        _ handle: GhosttyTerminal, _ option: GhosttyTerminalOption, _ value: UnsafeRawPointer?
    ) throws(VTTerminalError) {
        let result = ghostty_terminal_set(handle, option, value)
        guard result == GHOSTTY_SUCCESS else {
            throw VTTerminalError(
                description: "could not set terminal option \(option.rawValue) (error \(result.rawValue))")
        }
    }

    deinit {
        ghostty_terminal_free(handle)
    }

    @discardableResult
    func write(_ bytes: UnsafeRawBufferPointer) -> VTWriteResult {
        collector.reports.removeAll(keepingCapacity: true)
        collector.replies.removeAll(keepingCapacity: true)
        collector.shellEvents.removeAll(keepingCapacity: true)
        if let base = bytes.bindMemory(to: UInt8.self).baseAddress {
            ghostty_terminal_vt_write(handle, base, bytes.count)
        }
        return VTWriteResult(reports: collector.reports, replies: collector.replies, shellEvents: collector.shellEvents)
    }

    private static func convert(_ r: GhosttyTerminalProgramStatus) -> ProgramStatusReport {
        // 文字列はコールバックの間しか有効でないのでコピーする。空は「送られなかった」
        func text(_ s: GhosttyString) -> String? {
            guard let ptr = s.ptr, s.len > 0 else { return nil }
            return String(decoding: UnsafeBufferPointer(start: ptr, count: s.len), as: UTF8.self)
        }
        let state =
            switch r.state {
            case GHOSTTY_PROGRAM_STATUS_STATE_IDLE: "idle"
            case GHOSTTY_PROGRAM_STATUS_STATE_WORKING: "working"
            case GHOSTTY_PROGRAM_STATUS_STATE_DONE: "done"
            case GHOSTTY_PROGRAM_STATUS_STATE_BLOCKED: "blocked"
            case GHOSTTY_PROGRAM_STATUS_STATE_ERROR: "error"
            default: "clear"
            }
        let kind: String? =
            switch r.kind {
            case GHOSTTY_PROGRAM_STATUS_KIND_PERMISSION: "permission"
            case GHOSTTY_PROGRAM_STATUS_KIND_QUESTION: "question"
            case GHOSTTY_PROGRAM_STATUS_KIND_AUTH: "auth"
            default: nil
            }
        return ProgramStatusReport(
            state: state, id: text(r.id), kind: kind, progress: r.progress < 0 ? nil : Int(r.progress),
            app: text(r.app), title: text(r.title), msg: text(r.message))
    }

    func resize(cols: UInt16, rows: UInt16) {
        // huid はセルのピクセル寸法を知らないので 0 を渡す(vt は受け付ける)。偽の値を入れると
        // CSI 14 t などの報告がもっともらしい嘘になる
        ghostty_terminal_resize(handle, cols, rows, 0, 0)
    }

    var isAlternateScreen: Bool {
        var screen = GHOSTTY_TERMINAL_SCREEN_PRIMARY
        ghostty_terminal_get(handle, GHOSTTY_TERMINAL_DATA_ACTIVE_SCREEN, &screen)
        return screen == GHOSTTY_TERMINAL_SCREEN_ALTERNATE
    }

    // PALETTE は vt の既定パレットを OSC 4 で全色書き、hui のテーマの色を上書きしてしまう。
    // PWD は vt 1.1.0 でも ST の前に NUL が入るので、OSC 7 は自前で足す
    private static let replayExtras =
        GhosttyFormatterExtras(GHOSTTY_FORMATTER_EXTRAS_ALL)
        & ~GhosttyFormatterExtras(GHOSTTY_FORMATTER_EXTRA_PALETTE)
        & ~GhosttyFormatterExtras(GHOSTTY_FORMATTER_EXTRA_PWD)

    /// 今の状態を、別の端末に流すと同じ画面・スクロールバック・モードになる VT シーケンスにする。端末の状態は変えない
    func replay() -> Data {
        // 繋ぎ直した先の端末は空とは限らない(macOS の libghostty は中継を login 経由で起動し、huid を通らない
        // "Last login" が先に出ている)。formatter の書き出しは左上からの上書きなので、先に画面もスクロールバックも消す
        var out = Data("\u{1b}[H\u{1b}[2J\u{1b}[3J".utf8)
        if isAlternateScreen {
            if let primary = Self.primaryOfCopy(
                handle, marked: collector.sawSemanticPrompt, cursorMark: cursorMark)
            {
                out.append(primary)
            }
            out.append(Self.format(handle, emit: GHOSTTY_FORMATTER_FORMAT_VT, extras: Self.replayExtras))
        } else {
            out.append(
                Self.formatMarked(
                    handle, extras: Self.replayExtras, marked: collector.sawSemanticPrompt, cursorMark: cursorMark))
        }
        // formatter はタイトルを出さない
        let title = title
        if !title.isEmpty { out.append(Data("\u{1b}]2;\(title)\u{1b}\\".utf8)) }
        let pwd = pwd
        if !pwd.isEmpty { out.append(Data("\u{1b}]7;\(pwd)\u{1b}\\".utf8)) }
        return out
    }

    /// 最後の write で途中まで来ていたエスケープシーケンスか UTF-8 の文字。繋ぎ直した先に再生の後で流すと、続きの出力が正しく読まれる
    func continuation() -> Data {
        var buf: UnsafeMutablePointer<UInt8>?
        var len = 0
        let result = ghostty_terminal_continuation_alloc(handle, nil, &buf, &len)
        guard result == GHOSTTY_SUCCESS else {
            log("vt: continuation unavailable (\(result.rawValue))")
            return Data()
        }
        guard let buf else { return Data() }
        defer { ghostty_free(nil, buf, len) }
        return Data(bytes: buf, count: len)
    }

    // formatter は今の画面しか出さないので、alt 中は primary を出すために端末を snapshot で複製して
    // 複製だけを primary に戻す。元の端末で 1049 l を書くと alt の中身が消える。
    // 複製の 1049 h が保存するカーソルと primary 側の kitty keyboard のフラグを戻すため、extras はこの 4 つにする
    private static func primaryOfCopy(_ handle: GhosttyTerminal, marked: Bool, cursorMark: CursorMark?) -> Data? {
        var buf: UnsafeMutablePointer<UInt8>?
        var len = 0
        let encoded = ghostty_snapshot_encode_alloc(handle, nil, &buf, &len)
        guard encoded == GHOSTTY_SUCCESS, let buf else {
            log("vt: snapshot encode failed (\(encoded.rawValue)); replay has no primary screen")
            return nil
        }
        defer { ghostty_free(nil, buf, len) }
        var decoder: GhosttySnapshotDecoder?
        let made = ghostty_snapshot_decoder_new_buf(nil, &decoder, buf, len)
        guard made == GHOSTTY_SUCCESS, let decoder else {
            log("vt: snapshot decoder failed (\(made.rawValue)); replay has no primary screen")
            return nil
        }
        defer { ghostty_snapshot_decoder_free(decoder) }
        var copy: GhosttyTerminal?
        let decoded = ghostty_snapshot_decoder_decode(decoder, &copy)
        guard decoded == GHOSTTY_SUCCESS, let copy else {
            log("vt: snapshot decode failed (\(decoded.rawValue)); replay has no primary screen")
            return nil
        }
        defer { ghostty_terminal_free(copy) }
        // 複製はパーサの途中の状態まで引き継ぐので、先に CAN でシーケンスを打ち切らないと 1049 l がその続きとして食われる
        let leaveAlt = Array("\u{18}\u{1b}[?1049l".utf8)
        ghostty_terminal_vt_write(copy, leaveAlt, leaveAlt.count)
        let extras = GhosttyFormatterExtras(
            GHOSTTY_FORMATTER_EXTRA_CURSOR | GHOSTTY_FORMATTER_EXTRA_STYLE
                | GHOSTTY_FORMATTER_EXTRA_HYPERLINK | GHOSTTY_FORMATTER_EXTRA_KITTY_KEYBOARD)
        // 区別は元の端末の出来事から取る。複製の primary が input のまま終わると、1049 h で alt に引き継がれ、1049 l の後も残る
        return formatMarked(copy, extras: extras, marked: marked, cursorMark: cursorMark)
    }

    private struct CursorMark {
        var content: GhosttyCellSemanticContent
        var continuation = false
    }

    /// 端末が次に書く文字に付く区別。シェルが送った最後の出来事から決める
    private var cursorMark: CursorMark? {
        guard let event = collector.lastSemanticPrompt else { return nil }
        switch event.kind {
        case GHOSTTY_SEMANTIC_PROMPT_PROMPT_START:
            let continuation =
                event.prompt_kind == GHOSTTY_SEMANTIC_PROMPT_PROMPT_CONTINUATION
                || event.prompt_kind == GHOSTTY_SEMANTIC_PROMPT_PROMPT_SECONDARY
            return CursorMark(content: GHOSTTY_CELL_SEMANTIC_PROMPT, continuation: continuation)
        case GHOSTTY_SEMANTIC_PROMPT_INPUT_START: return CursorMark(content: GHOSTTY_CELL_SEMANTIC_INPUT)
        // D も vt ではカーソルを output に戻す
        case GHOSTTY_SEMANTIC_PROMPT_OUTPUT_START, GHOSTTY_SEMANTIC_PROMPT_COMMAND_END:
            return CursorMark(content: GHOSTTY_CELL_SEMANTIC_OUTPUT)
        default: return nil
        }
    }

    // プロンプトの印は、置いた行の行単位の印(prompt / continuation)も決める。A は fresh-line もするので行の先頭だけで使い、
    // 行の途中では改行しない P を使う
    private static func mark(_ content: GhosttyCellSemanticContent, continuation: Bool, atLineStart: Bool) -> Data {
        switch content {
        case GHOSTTY_CELL_SEMANTIC_PROMPT:
            if continuation { return Data("\u{1b}]133;P;k=s\u{07}".utf8) }
            return Data(atLineStart ? "\u{1b}]133;A\u{07}".utf8 : "\u{1b}]133;P\u{07}".utf8)
        case GHOSTTY_CELL_SEMANTIC_INPUT: return Data("\u{1b}]133;B\u{07}".utf8)
        default: return Data("\u{1b}]133;C\u{07}".utf8)
        }
    }

    // formatter は OSC 133 を出さないので、セルの区別から印を組み直して本文に挟む。前置き(モード・タブストップなど)と
    // 後置き(カーソル位置など)は全体の書き出しのものを使い、本文だけを差し替える。
    // 差し替える位置が 1 つに決まらなければ印なしのまま返す。印が無くなるだけで、画面は今までどおり戻る
    private static func formatMarked(
        _ handle: GhosttyTerminal, extras: GhosttyFormatterExtras, marked: Bool, cursorMark: CursorMark?
    ) -> Data {
        var full = format(handle, emit: GHOSTTY_FORMATTER_FORMAT_VT, extras: extras)
        var body: Body?
        if marked {
            body = markedBody(handle)
            if body == nil { log("vt: reading cells for OSC 133 failed; replay has no OSC 133") }
        }
        var state = body?.state ?? GHOSTTY_CELL_SEMANTIC_OUTPUT
        if let padding = trailingPadding(handle, full: full, extras: extras) {
            var bytes = Data()
            // prompt / input のままの LF は、足した行に continuation の行単位の印を付ける
            if state != GHOSTTY_CELL_SEMANTIC_OUTPUT {
                bytes.append(mark(GHOSTTY_CELL_SEMANTIC_OUTPUT, continuation: false, atLineStart: false))
                state = GHOSTTY_CELL_SEMANTIC_OUTPUT
            }
            for _ in 0..<padding.rows { bytes.append(contentsOf: [0x0d, 0x0a]) }
            full.insert(contentsOf: bytes, at: full.startIndex + padding.at)
        }
        guard let body else { return full }
        var out: Data
        if body.marked == body.plain {
            out = full
        } else {
            guard !body.plain.isEmpty, let range = full.range(of: body.plain),
                full.range(of: body.plain, in: full.index(after: range.lowerBound)..<full.endIndex) == nil
            else {
                log(
                    "vt: replay body not found once in formatter output (\(body.plain.count) of \(full.count) bytes); replay has no OSC 133"
                )
                return full
            }
            out = Data(full[..<range.lowerBound])
            out.append(body.marked)
            out.append(full[range.upperBound...])
        }
        // 後置きでカーソルを元の位置に戻した後に置く。プロンプトの印はカーソルの行に行単位の印を付けるので、本文の最後の行に置くと別の行に付く
        if let cursorMark, cursorMark.content != state {
            out.append(mark(cursorMark.content, continuation: cursorMark.continuation, atLineStart: false))
        }
        return out
    }

    // formatter は末尾の空行を出さない。スクロールバックがあると受け手の画面はその行数だけ上にずれ、後置きの CUP(画面内の座標)が
    // 過去の出力の上を指す。本文の直後に同じ数の改行を足してそろえる。後置きの後だと、戻した背景色やスクロール領域が足す行に効く
    private static func trailingPadding(
        _ handle: GhosttyTerminal, full: Data, extras: GhosttyFormatterExtras
    ) -> (at: Int, rows: Int)? {
        var cols: UInt16 = 0
        var rows: UInt16 = 0
        var totalRows = 0
        guard ghostty_terminal_get(handle, GHOSTTY_TERMINAL_DATA_COLS, &cols) == GHOSTTY_SUCCESS,
            ghostty_terminal_get(handle, GHOSTTY_TERMINAL_DATA_ROWS, &rows) == GHOSTTY_SUCCESS,
            ghostty_terminal_get(handle, GHOSTTY_TERMINAL_DATA_TOTAL_ROWS, &totalRows) == GHOSTTY_SUCCESS,
            cols > 0, totalRows > Int(rows),
            let formatter = try? Formatter(
                handle, emit: GHOSTTY_FORMATTER_FORMAT_VT,
                extras: GhosttyFormatterExtras(GHOSTTY_FORMATTER_EXTRAS_NONE), unwrap: false)
        else { return nil }
        // 空行かどうか(背景色だけの行は空行でない)は formatter の判定に任せる
        var blank = 0
        while blank < totalRows {
            let y = totalRows - 1 - blank
            guard let start = gridRef(handle, 0, y), let end = gridRef(handle, Int(cols) - 1, y) else { return nil }
            formatter.select(GhosttySelection(start: start, end: end, rectangle: false))
            guard let row = try? formatter.format() else { return nil }
            if !row.isEmpty { break }
            blank += 1
        }
        // 本文が 1 行も無くても、受け手のカーソルは 1 行目にいる
        let padding = min(blank, totalRows - 1)
        guard padding > 0 else { return nil }
        // 本文より前に出るのはモードとタブストップだけなので、その 2 つだけの書き出しは全体の「前置き + 本文」と一致する
        let head = format(
            handle, emit: GHOSTTY_FORMATTER_FORMAT_VT,
            extras: extras
                & GhosttyFormatterExtras(GHOSTTY_FORMATTER_EXTRA_MODES | GHOSTTY_FORMATTER_EXTRA_TABSTOPS))
        guard full.starts(with: head) else {
            log("vt: replay body end not found in formatter output; cursor may be \(padding) rows off")
            return nil
        }
        return (head.count, padding)
    }

    private struct Body {
        var plain = Data()
        var marked = Data()
        /// 本文の最後の印が示す区別。印が 1 つも無ければ output
        var state = GHOSTTY_CELL_SEMANTIC_OUTPUT
    }

    /// 本文を論理行ごとに書き出し、印なしのもの(全体の書き出しの中を探す用)と印つきのものを作る
    private static func markedBody(_ handle: GhosttyTerminal) -> Body? {
        var cols: UInt16 = 0
        var totalRows = 0
        guard ghostty_terminal_get(handle, GHOSTTY_TERMINAL_DATA_COLS, &cols) == GHOSTTY_SUCCESS,
            ghostty_terminal_get(handle, GHOSTTY_TERMINAL_DATA_TOTAL_ROWS, &totalRows) == GHOSTTY_SUCCESS,
            cols > 0,
            let formatter = try? Formatter(
                handle, emit: GHOSTTY_FORMATTER_FORMAT_VT,
                extras: GhosttyFormatterExtras(GHOSTTY_FORMATTER_EXTRAS_NONE), unwrap: true)
        else { return nil }
        let reader = BodyReader(handle: handle, formatter: formatter, lastX: Int(cols) - 1, totalRows: totalRows)

        var lines: [(plain: Data, marked: Data, state: GhosttyCellSemanticContent)] = []
        var state = GHOSTTY_CELL_SEMANTIC_OUTPUT
        var y = 0
        while y < totalRows {
            let first = y
            guard let line = reader.scan(from: first, state: &state),
                let plain = reader.piece((0, first), (reader.lastX, line.last), trim: true),
                let marked = reader.marked(plain, with: line.changes, first: first, last: line.last)
            else { return nil }
            lines.append((plain, marked, state))
            y = line.last + 1
        }
        // 全体の書き出しは末尾の空行を出さない。空行には文字のあるセルが無く、そこに付く行単位の印はカーソルの行のものなので、
        // 本文の後に足す印が受け持つ
        while let line = lines.last, line.plain.isEmpty { lines.removeLast() }
        var body = Body(state: lines.last?.state ?? GHOSTTY_CELL_SEMANTIC_OUTPUT)
        let crlf = Data("\r\n".utf8)
        for (i, line) in lines.enumerated() {
            if i > 0 {
                body.plain.append(crlf)
                body.marked.append(crlf)
            }
            body.plain.append(line.plain)
            body.marked.append(line.marked)
        }
        return body
    }

    private typealias CellPoint = (x: Int, y: Int)

    /// 印を挟む位置と、そこから始まる区別
    private struct MarkChange {
        var at: CellPoint
        var content: GhosttyCellSemanticContent
        var continuation: Bool
    }

    /// 本文を論理行(折り返しで続く行をまとめたもの)ずつ読む
    private struct BodyReader {
        let handle: GhosttyTerminal
        let formatter: Formatter
        let lastX: Int
        let totalRows: Int

        private func next(_ p: CellPoint) -> CellPoint { p.x < lastX ? (p.x + 1, p.y) : (0, p.y + 1) }
        private func previous(_ p: CellPoint) -> CellPoint { p.x > 0 ? (p.x - 1, p.y) : (lastX, p.y - 1) }

        func piece(_ from: CellPoint, _ to: CellPoint, trim: Bool) -> Data? {
            guard let start = VTTerminal.gridRef(handle, from.x, from.y),
                let end = VTTerminal.gridRef(handle, to.x, to.y)
            else { return nil }
            formatter.select(GhosttySelection(start: start, end: end, rectangle: false))
            formatter.setTrim(trim)
            return try? formatter.format()
        }

        /// `first` から始まる論理行のセルを読み、最後の行と印を挟む位置を返す。`state` は直前までの区別で、読んだぶん進める。
        /// 挟む位置は区別が変わるセルではなく、その手前で最後に文字のあるセルの直後にする。
        /// 書き出しは範囲の末尾の書かれていないセルを落とすが、先頭のものは CUF で出すので、間の空きを後ろの範囲に入れる
        func scan(
            from first: Int, state: inout GhosttyCellSemanticContent
        ) -> (last: Int, changes: [MarkChange])? {
            var changes: [MarkChange] = []
            var afterText: CellPoint = (0, first)
            var y = first
            while true {
                guard var rowRef = VTTerminal.gridRef(handle, 0, y),
                    let rowFlag = VTTerminal.rowSemanticPrompt(&rowRef)
                else { return nil }
                let continuation = rowFlag == GHOSTTY_ROW_SEMANTIC_PROMPT_CONTINUATION
                // 行単位の印は区別が変わらなくても要る。続けて空のプロンプトを出した行や PS2 の行は、印が無いと受け手で
                // 前の行の続き(continuation)や prompt と読まれる
                if y == first, rowFlag != GHOSTTY_ROW_SEMANTIC_NONE {
                    changes.append(
                        MarkChange(at: (0, first), content: GHOSTTY_CELL_SEMANTIC_PROMPT, continuation: continuation))
                    state = GHOSTTY_CELL_SEMANTIC_PROMPT
                }
                for x in 0...lastX {
                    guard var ref = VTTerminal.gridRef(handle, x, y) else { return nil }
                    var cell: GhosttyCell = 0
                    var hasText = false
                    var wide = GHOSTTY_CELL_WIDE_NARROW
                    guard ghostty_grid_ref_cell(&ref, &cell) == GHOSTTY_SUCCESS,
                        ghostty_cell_get(cell, GHOSTTY_CELL_DATA_HAS_TEXT, &hasText) == GHOSTTY_SUCCESS,
                        ghostty_cell_get(cell, GHOSTTY_CELL_DATA_WIDE, &wide) == GHOSTTY_SUCCESS
                    else { return nil }
                    if wide == GHOSTTY_CELL_WIDE_SPACER_TAIL, afterText == (x, y) {
                        afterText = next((x, y))
                    }
                    // 文字の無いセルは直前の区別を引き継ぐ。プロンプト行の右の空白は output と読めるが、そこで出力に戻ったとはしない
                    guard hasText else { continue }
                    if let content = VTTerminal.semanticContent(&ref), content != state {
                        changes.append(MarkChange(at: afterText, content: content, continuation: continuation))
                        state = content
                    }
                    afterText = next((x, y))
                }
                guard let wraps = wraps(row: y) else { return nil }
                guard wraps, y + 1 < totalRows else { break }
                y += 1
            }
            return (y, changes)
        }

        private func wraps(row y: Int) -> Bool? {
            guard var ref = VTTerminal.gridRef(handle, 0, y) else { return nil }
            var row: GhosttyRow = 0
            var wrap = false
            guard ghostty_grid_ref_row(&ref, &row) == GHOSTTY_SUCCESS,
                ghostty_row_get(row, GHOSTTY_ROW_DATA_WRAP, &wrap) == GHOSTTY_SUCCESS
            else { return nil }
            return wrap
        }

        /// 論理行 `first...last` の書き出しに印を挟んだもの。`plain` はその行の印なしの書き出し
        func marked(_ plain: Data, with changes: [MarkChange], first: Int, last: Int) -> Data? {
            guard !changes.isEmpty else { return plain }
            var marked = Data()
            var from: CellPoint = (0, first)
            for change in changes {
                if change.at != from {
                    // 既定の TRIM は範囲の末尾の空白も落とし、「$ 」の後の入力が 1 桁左にずれる
                    guard let head = piece(from, previous(change.at), trim: false) else { return nil }
                    marked.append(head)
                }
                marked.append(
                    VTTerminal.mark(
                        change.content, continuation: change.continuation, atLineStart: change.at == (0, first)))
                from = change.at
            }
            guard let tail = piece(from, (lastX, last), trim: true) else { return nil }
            marked.append(tail)
            return marked
        }
    }

    /// libghostty-vt の formatter 1 つ。範囲や trim を変えながら同じ端末を何度も書き出せる
    private final class Formatter {
        struct Failure: Error {
            var stage: String
            var code: GhosttyResult
        }

        private let raw: GhosttyFormatter

        init(
            _ handle: GhosttyTerminal, emit: GhosttyFormatterFormat, extras: GhosttyFormatterExtras, unwrap: Bool
        ) throws(Failure) {
            var made: GhosttyFormatter?
            let result = ghostty_formatter_terminal_new(nil, &made, handle)
            guard result == GHOSTTY_SUCCESS, let made else { throw Failure(stage: "formatter", code: result) }
            raw = made
            var emit = emit
            var extras = extras
            var unwrap = unwrap
            ghostty_formatter_set(raw, GHOSTTY_FORMATTER_OPT_EMIT, &emit)
            ghostty_formatter_set(raw, GHOSTTY_FORMATTER_OPT_EXTRAS, &extras)
            ghostty_formatter_set(raw, GHOSTTY_FORMATTER_OPT_UNWRAP, &unwrap)
        }

        deinit {
            ghostty_formatter_free(raw)
        }

        func select(_ selection: GhosttySelection) {
            var selection = selection
            ghostty_formatter_set(raw, GHOSTTY_FORMATTER_OPT_SELECTION, &selection)
        }

        func setTrim(_ trim: Bool) {
            var trim = trim
            ghostty_formatter_set(raw, GHOSTTY_FORMATTER_OPT_TRIM, &trim)
        }

        func format() throws(Failure) -> Data {
            var buf: UnsafeMutablePointer<UInt8>?
            var len = 0
            let result = ghostty_formatter_format_alloc(raw, nil, &buf, &len)
            guard result == GHOSTTY_SUCCESS else { throw Failure(stage: "format", code: result) }
            guard let buf else { return Data() }
            defer { ghostty_free(nil, buf, len) }
            return Data(bytes: buf, count: len)
        }
    }

    static func format(
        _ handle: GhosttyTerminal, emit: GhosttyFormatterFormat, extras: GhosttyFormatterExtras,
        selection: GhosttySelection? = nil
    ) -> Data {
        do {
            // 既定では折り返した行の境目にも CRLF を出し、受け手で本物の改行になって広げても繋がらない。
            // 1 行のまま出せば受け手が自分の幅で折り返し直す
            let formatter = try Formatter(
                handle, emit: emit, extras: extras, unwrap: emit == GHOSTTY_FORMATTER_FORMAT_VT)
            if let selection { formatter.select(selection) }
            return try formatter.format()
        } catch {
            log("vt: \(error.stage) failed (\(error.code.rawValue))")
            return Data()
        }
    }

    static func rowSemanticPrompt(_ ref: inout GhosttyGridRef) -> GhosttyRowSemanticPrompt? {
        var row: GhosttyRow = 0
        guard ghostty_grid_ref_row(&ref, &row) == GHOSTTY_SUCCESS else { return nil }
        var flag = GHOSTTY_ROW_SEMANTIC_NONE
        guard ghostty_row_get(row, GHOSTTY_ROW_DATA_SEMANTIC_PROMPT, &flag) == GHOSTTY_SUCCESS else { return nil }
        return flag
    }

    static func gridRef(_ handle: GhosttyTerminal, _ x: Int, _ y: Int) -> GhosttyGridRef? {
        var point = GhosttyPoint()
        point.tag = GHOSTTY_POINT_TAG_SCREEN
        point.value.coordinate = GhosttyPointCoordinate(x: UInt16(clamping: x), y: UInt32(clamping: y))
        var ref = GhosttyGridRef()
        guard ghostty_terminal_grid_ref(handle, point, &ref) == GHOSTTY_SUCCESS else { return nil }
        return ref
    }

    static func semanticContent(_ ref: inout GhosttyGridRef) -> GhosttyCellSemanticContent? {
        var cell: GhosttyCell = 0
        guard ghostty_grid_ref_cell(&ref, &cell) == GHOSTTY_SUCCESS else { return nil }
        var content = GHOSTTY_CELL_SEMANTIC_OUTPUT
        guard ghostty_cell_get(cell, GHOSTTY_CELL_DATA_SEMANTIC_CONTENT, &content) == GHOSTTY_SUCCESS else {
            return nil
        }
        return content
    }

    var title: String { string(GHOSTTY_TERMINAL_DATA_TITLE) }

    var pwd: String { string(GHOSTTY_TERMINAL_DATA_PWD) }

    // 返る ptr は次に端末を変える呼び出しまでしか有効でないので、ここで String にコピーする
    private func string(_ data: GhosttyTerminalData) -> String {
        var s = GhosttyString()
        guard ghostty_terminal_get(handle, data, &s) == GHOSTTY_SUCCESS, let ptr = s.ptr, s.len > 0 else { return "" }
        return String(decoding: UnsafeBufferPointer(start: ptr, count: s.len), as: UTF8.self)
    }
}
