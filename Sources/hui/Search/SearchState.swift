// Ghostty v1.4.0 macos/Sources/Ghostty/Surface View/OSSurfaceView.swift から移植(MIT)
import Combine

@MainActor
final class SearchState: ObservableObject {
    @Published var needle: String
    /// nil は件数が未確定(検索中)。
    @Published var total: UInt?
    /// 0 始まり。nil は未選択。
    @Published var selected: UInt?
    /// 増えるたびに SearchBarView が入力欄にフォーカスを置く。バーが出ている状態で再度 START_SEARCH が来たとき用。
    @Published private(set) var focusGeneration = 0

    init(needle: String = "") {
        self.needle = needle
    }

    func requestFocus() {
        focusGeneration += 1
    }

    nonisolated static func countText(selected: UInt?, total: UInt?) -> String? {
        switch (selected, total) {
        case (nil, nil): nil
        case (nil, let total?): "-/\(total)"
        case (let selected?, let total?): "\(selected + 1)/\(total)"
        case (let selected?, nil): "\(selected + 1)/?"
        }
    }
}
