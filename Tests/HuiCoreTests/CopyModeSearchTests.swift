import Testing

@testable import HuiCore

private func bytes(_ s: String) -> [UInt8] { Array(s.utf8) }

@Test func occurrencesIgnoreAsciiCaseAndOverlap() {
    #expect(CopyModeSearch.occurrences(of: bytes("ab"), in: bytes("xAbab-AB")) == [1, 3, 6])
    #expect(CopyModeSearch.occurrences(of: bytes("aa"), in: bytes("aaa")) == [0, 1])
    #expect(CopyModeSearch.occurrences(of: bytes("あ"), in: bytes("かあ亜あ")) == [3, 9])
    #expect(CopyModeSearch.occurrences(of: bytes("Ä"), in: bytes("ä")) == [])
    #expect(CopyModeSearch.occurrences(of: [], in: bytes("abc")) == [])
    #expect(CopyModeSearch.occurrences(of: bytes("abcd"), in: bytes("abc")) == [])
}

@Test func nextMovesForwardAndBackwardWithWrap() {
    let occ = [5, 20, 40]
    #expect(CopyModeSearch.next(in: occ, from: 0, direction: .forward) == 5)
    #expect(CopyModeSearch.next(in: occ, from: 5, direction: .forward) == 5)
    #expect(CopyModeSearch.next(in: occ, from: 6, direction: .forward) == 20)
    #expect(CopyModeSearch.next(in: occ, from: 41, direction: .forward) == 5)
    #expect(CopyModeSearch.next(in: occ, from: 40, direction: .backward) == 20)
    #expect(CopyModeSearch.next(in: occ, from: 5, direction: .backward) == 40)
    #expect(CopyModeSearch.next(in: [], from: 0, direction: .forward) == nil)
}

@Test func nextWrapsToItself() {
    #expect(CopyModeSearch.next(in: [7], from: 8, direction: .forward) == 7)
    #expect(CopyModeSearch.next(in: [7], from: 7, direction: .backward) == 7)
}

@Test func backwardFromMatchStartSkipsItself() {
    // カーソルが出現 20 の先頭に立っているとき、E(手前のセルまでの長さ)は 20 以下なので前の出現へ行く
    #expect(CopyModeSearch.next(in: [5, 20, 40], from: 20, direction: .backward) == 5)
    // forward は I(セルの直後までの長さ)= 21 以上なので次の出現へ行く
    #expect(CopyModeSearch.next(in: [5, 20, 40], from: 21, direction: .forward) == 40)
}

@Test func lowerBoundFindsFirstTrue() {
    var calls = 0
    #expect(
        CopyModeSearch.lowerBound(0, 99) {
            calls += 1
            return $0 >= 37
        } == 37)
    #expect(calls <= 8)
    #expect(CopyModeSearch.lowerBound(0, 99) { $0 >= 0 } == 0)
    #expect(CopyModeSearch.lowerBound(0, 99) { $0 >= 99 } == 99)
    #expect(CopyModeSearch.lowerBound(0, 99) { _ in false } == nil)
    #expect(CopyModeSearch.lowerBound(5, 5) { $0 >= 5 } == 5)
    #expect(CopyModeSearch.lowerBound(5, 4) { _ in true } == nil)
}

@Test func directionOpposite() {
    #expect(CopyModeSearch.Direction.forward.opposite == .backward)
    #expect(CopyModeSearch.Direction.backward.opposite == .forward)
}
