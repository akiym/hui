import Testing

@testable import HuiCore

@Test func insertionIndexCountsElementsWhoseCenterIsBefore() {
    let centers: [Double] = [10, 30, 50]
    #expect(DragReorder.insertionIndex(centers: centers, position: 5) == 0)
    #expect(DragReorder.insertionIndex(centers: centers, position: 10) == 0)
    #expect(DragReorder.insertionIndex(centers: centers, position: 11) == 1)
    #expect(DragReorder.insertionIndex(centers: centers, position: 40) == 2)
    #expect(DragReorder.insertionIndex(centers: centers, position: 51) == 3)
}

@Test func insertionIndexBeforeFirstAndAfterLast() {
    let centers: [Double] = [10, 30]
    #expect(DragReorder.insertionIndex(centers: centers, position: -100) == 0)
    #expect(DragReorder.insertionIndex(centers: centers, position: 1000) == 2)
    #expect(DragReorder.insertionIndex(centers: [], position: 0) == 0)
}

@Test func destinationIsNilWhenOrderUnchanged() {
    #expect(DragReorder.destination(insertion: 1, source: 1) == nil)
    #expect(DragReorder.destination(insertion: 2, source: 1) == nil)
    #expect(DragReorder.destination(insertion: 0, source: 0) == nil)
    #expect(DragReorder.destination(insertion: 1, source: 0) == nil)
}

@Test func destinationShiftsForwardMovesByOne() {
    #expect(DragReorder.destination(insertion: 3, source: 0) == 2)
    #expect(DragReorder.destination(insertion: 2, source: 0) == 1)
    #expect(DragReorder.destination(insertion: 0, source: 2) == 0)
    #expect(DragReorder.destination(insertion: 1, source: 2) == 1)
}
