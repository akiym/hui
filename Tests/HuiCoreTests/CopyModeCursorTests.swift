import Testing

@testable import HuiCore

private func cursor(column: Int = 5, row: Int = 3, columns: Int = 80, rows: Int = 24) -> CopyModeCursor {
    CopyModeCursor(
        imeX: 2 + Double(column) * 8 + 4, imeY: 2 + Double(row) * 16 + 16, cellWidth: 8, cellHeight: 16,
        columns: columns, rows: rows)
}

@Test func originAndCellAreDerivedFromImePoint() {
    let c = cursor()
    #expect(c.originX == 2 && c.originY == 2)
    #expect(c.column == 5 && c.row == 3)
    #expect(c.frame == Rect(x: 42, y: 50, width: 8, height: 16))
}

@Test func pressAndDragStraddleTheSixtyPercentThreshold() {
    let c = cursor()
    #expect(c.pressX == 42 + 8 * 0.2 && c.dragX == 42 + 8 * 0.9)
    #expect(c.pressY == 58 && c.dragY == 58)
    let threshold = c.frame.x + c.cellWidth * 0.6
    #expect(c.pressX > c.frame.x && c.pressX < threshold && c.dragX > threshold && c.dragX < c.frame.x + c.cellWidth)
}

@Test func movesByOneCellAndClampsAtEdges() {
    var c = cursor(column: 0, row: 0)
    #expect(c.move(.left) == nil && c.column == 0)
    #expect(c.move(.up) == "scroll_page_lines:-1" && c.row == 0)
    #expect(c.move(.right) == nil && c.column == 1)
    #expect(c.move(.down) == nil && c.row == 1)
    var last = cursor(column: 79, row: 23)
    #expect(last.move(.right) == nil && last.column == 79)
    #expect(last.move(.down) == "scroll_page_lines:1" && last.row == 23)
}

@Test func lineAndPageCommands() {
    var c = cursor()
    #expect(c.move(.lineStart) == nil && c.column == 0)
    #expect(c.move(.lineEnd) == nil && c.column == 79)
    #expect(c.move(.halfPageUp) == "scroll_page_fractional:-0.5" && c.row == 3)
    #expect(c.move(.halfPageDown) == "scroll_page_fractional:0.5" && c.row == 3)
    #expect(c.move(.pageUp) == "scroll_page_up" && c.row == 3)
    #expect(c.move(.pageDown) == "scroll_page_down" && c.row == 3)
    #expect(c.move(.top) == "scroll_to_top" && c.row == 0)
    #expect(c.move(.bottom) == "scroll_to_bottom" && c.row == 23)
    #expect(c.move(.beginSelection) == nil && c.move(.copyAndExit) == nil && c.move(.cancel) == nil)
}

@Test func degenerateGridStaysAtOrigin() {
    var one = CopyModeCursor(imeX: 6, imeY: 18, cellWidth: 8, cellHeight: 16, columns: 1, rows: 1)
    #expect(one.column == 0 && one.row == 0)
    _ = one.move(.right)
    _ = one.move(.lineEnd)
    _ = one.move(.bottom)
    #expect(one.column == 0 && one.row == 0)
    let zero = CopyModeCursor(imeX: 0, imeY: 0, cellWidth: 0, cellHeight: 0, columns: 0, rows: 0)
    #expect(zero.column == 0 && zero.row == 0)
    #expect(zero.frame == Rect(x: 0, y: 0, width: 0, height: 0))
}

@Test func fractionalCellSizesKeepColumnAndOrigin() {
    for padding in [0.0, 2.0] {
        for column in 0..<80 {
            let c = CopyModeCursor(
                imeX: padding + Double(column) * 8.4 + 4.2, imeY: padding + Double(column % 24) * 17.3 + 17.3,
                cellWidth: 8.4, cellHeight: 17.3, columns: 80, rows: 24)
            #expect(c.column == column && c.row == column % 24)
            #expect(abs(c.originX - padding) < 1e-6 && abs(c.originY - padding) < 1e-6)
        }
    }
}

@Test func zeroPaddingToleratesTinyNegativeError() {
    let c = CopyModeCursor(
        imeX: 4.2 - 1e-13, imeY: 17.3 - 1e-13, cellWidth: 8.4, cellHeight: 17.3, columns: 80, rows: 24)
    #expect(c.originX == 0 && c.originY == 0 && c.column == 0 && c.row == 0)
}

@Test func placeClampsToGrid() {
    var c = cursor()
    c.place(column: 10, row: 7)
    #expect(c.column == 10 && c.row == 7)
    c.place(column: 200, row: -3)
    #expect(c.column == 79 && c.row == 0)
    c.place(column: -1, row: 99)
    #expect(c.column == 0 && c.row == 23)
}
