import CGhosttyVT
import Foundation

@testable import HuiDaemon

/// 端末の中身をテストから確かめるための読み出し。huid 自身は使わない
extension VTTerminal {
    @discardableResult
    func write(_ bytes: Data) -> VTWriteResult {
        bytes.withUnsafeBytes { write($0) }
    }

    var size: (cols: UInt16, rows: UInt16) {
        var cols: UInt16 = 0
        var rows: UInt16 = 0
        ghostty_terminal_get(handle, GHOSTTY_TERMINAL_DATA_COLS, &cols)
        ghostty_terminal_get(handle, GHOSTTY_TERMINAL_DATA_ROWS, &rows)
        return (cols, rows)
    }

    /// active screen の中でのカーソル位置(0 始まり)
    var cursor: (x: UInt16, y: UInt16) {
        var x: UInt16 = 0
        var y: UInt16 = 0
        ghostty_terminal_get(handle, GHOSTTY_TERMINAL_DATA_CURSOR_X, &x)
        ghostty_terminal_get(handle, GHOSTTY_TERMINAL_DATA_CURSOR_Y, &y)
        return (x, y)
    }

    func plainText() -> String {
        String(
            decoding: Self.format(
                handle, emit: GHOSTTY_FORMATTER_FORMAT_PLAIN,
                extras: GhosttyFormatterExtras(GHOSTTY_FORMATTER_EXTRAS_NONE)),
            as: UTF8.self)
    }

    /// screen 座標(スクロールバックを含む)のセルから、vt がコマンドの出力として選ぶ範囲の文字列。選べなければ nil
    func selectedOutput(row: Int, column: Int) -> String? {
        guard var ref = Self.gridRef(handle, column, row) else { return nil }
        var selection = GhosttySelection()
        guard ghostty_terminal_select_output(handle, &ref, &selection) == GHOSTTY_SUCCESS else { return nil }
        return String(
            decoding: Self.format(
                handle, emit: GHOSTTY_FORMATTER_FORMAT_PLAIN,
                extras: GhosttyFormatterExtras(GHOSTTY_FORMATTER_EXTRAS_NONE), selection: selection),
            as: UTF8.self)
    }

    func semanticContent(row: Int, column: Int) -> GhosttyCellSemanticContent? {
        guard var ref = Self.gridRef(handle, column, row) else { return nil }
        return Self.semanticContent(&ref)
    }

    func rowSemanticPrompt(row: Int) -> GhosttyRowSemanticPrompt? {
        guard var ref = Self.gridRef(handle, 0, row) else { return nil }
        return Self.rowSemanticPrompt(&ref)
    }
}
