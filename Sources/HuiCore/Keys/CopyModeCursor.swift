import Foundation

public struct CopyModeCursor: Equatable, Sendable {
    public private(set) var column: Int
    public private(set) var row: Int
    public let cellWidth: Double, cellHeight: Double
    public let originX: Double, originY: Double
    public let columns: Int, rows: Int

    /// imeX はカーソルセルの中心 x、imeY はカーソルセルの下端 y(ghostty_surface_ime_point が返す値)
    public init(imeX: Double, imeY: Double, cellWidth: Double, cellHeight: Double, columns: Int, rows: Int) {
        self.cellWidth = cellWidth
        self.cellHeight = cellHeight
        self.columns = columns
        self.rows = rows
        guard cellWidth > 0, cellHeight > 0, columns > 0, rows > 0 else {
            originX = 0
            originY = 0
            column = 0
            row = 0
            return
        }
        // padding はセル幅/高さ未満なので、セル境界からの剰余で格子の左上が求まる
        func remainder(_ value: Double, _ cell: Double) -> Double {
            var r = value.truncatingRemainder(dividingBy: cell)
            if r < 0 { r += cell }
            // 小数のセルサイズでは境界ちょうどの値が ±ε にずれるので、0 に丸めて origin が 1 セル分ずれるのを防ぐ
            return (r < cell * 1e-9 || r > cell * (1 - 1e-9)) ? 0 : r
        }
        let ox = remainder(imeX - cellWidth / 2, cellWidth)
        let oy = remainder(imeY - cellHeight, cellHeight)
        originX = ox
        originY = oy
        column = min(max(0, Int(((imeX - cellWidth / 2 - ox) / cellWidth).rounded())), columns - 1)
        row = min(max(0, Int(((imeY - cellHeight - oy) / cellHeight).rounded())), rows - 1)
    }

    public var frame: Rect {
        Rect(
            x: originX + Double(column) * cellWidth, y: originY + Double(row) * cellHeight, width: cellWidth,
            height: cellHeight)
    }

    /// 端を越えたときに送る binding action。越えなければ nil
    public mutating func move(_ command: CopyModeCommand) -> String? {
        switch command {
        case .left:
            column = min(max(0, column - 1), max(0, columns - 1))
            return nil
        case .right:
            column = max(0, min(columns - 1, column + 1))
            return nil
        case .up:
            if row == 0 { return "scroll_page_lines:-1" }
            row -= 1
            return nil
        case .down:
            if row >= rows - 1 { return "scroll_page_lines:1" }
            row += 1
            return nil
        case .lineStart:
            column = 0
            return nil
        case .lineEnd:
            column = max(0, columns - 1)
            return nil
        case .halfPageUp: return "scroll_page_fractional:-0.5"
        case .halfPageDown: return "scroll_page_fractional:0.5"
        case .pageUp: return "scroll_page_up"
        case .pageDown: return "scroll_page_down"
        case .top:
            row = 0
            return "scroll_to_top"
        case .bottom:
            row = max(0, rows - 1)
            return "scroll_to_bottom"
        case .beginSelection, .copyAndExit, .cancel,
            .searchForward, .searchBackward, .searchNext, .searchPrevious:
            return nil
        }
    }

    public mutating func place(column: Int, row: Int) {
        self.column = max(0, min(columns - 1, column))
        self.row = max(0, min(rows - 1, row))
    }

    public var pressX: Double { frame.x + cellWidth * 0.2 }
    public var dragX: Double { frame.x + cellWidth * 0.9 }
    public var pressY: Double { frame.y + cellHeight / 2 }
    public var dragY: Double { pressY }
}
