import Testing

@testable import hui

@MainActor
@Suite struct SearchStateTests {
    @Test func countTextIsNilWithoutResults() {
        #expect(SearchState.countText(selected: nil, total: nil) == nil)
    }

    @Test func countTextShowsTotalWithoutSelection() {
        #expect(SearchState.countText(selected: nil, total: 12) == "-/12")
    }

    @Test func countTextShowsSelectedAndTotal() {
        #expect(SearchState.countText(selected: 2, total: 12) == "3/12")
    }

    @Test func countTextShowsSelectedWhileCounting() {
        #expect(SearchState.countText(selected: 2, total: nil) == "3/?")
    }

    @Test func requestFocusBumpsGeneration() {
        let state = SearchState()
        let before = state.focusGeneration
        state.requestFocus()
        #expect(state.focusGeneration == before + 1)
    }
}
