public enum CopyModeSearch {
    public enum Direction: Sendable, Equatable {
        case forward, backward

        public var opposite: Direction { self == .forward ? .backward : .forward }
    }

    /// ASCII 英字だけを大文字小文字無視で比べる。非 ASCII のバイトは厳密一致。
    public static func occurrences(of needle: [UInt8], in text: [UInt8]) -> [Int] {
        guard !needle.isEmpty, needle.count <= text.count else { return [] }
        let folded = needle.map(fold)
        let textFolded = text.map(fold)
        var result: [Int] = []
        for start in 0...(text.count - needle.count) {
            var i = 0
            while i < folded.count, textFolded[start + i] == folded[i] { i += 1 }
            if i == folded.count { result.append(start) }
        }
        return result
    }

    /// `occurrences` は昇順。forward は current 以上、backward は current 未満の出現を選び、無ければ反対端へ回り込む。
    public static func next(in occurrences: [Int], from current: Int, direction: Direction) -> Int? {
        switch direction {
        case .forward: occurrences.first { $0 >= current } ?? occurrences.first
        case .backward: occurrences.last { $0 < current } ?? occurrences.last
        }
    }

    /// 単調な述語が最初に true になる `[lo, hi]` 内の値。
    public static func lowerBound(_ lo: Int, _ hi: Int, where predicate: (Int) -> Bool) -> Int? {
        guard lo <= hi else { return nil }
        var low = lo
        var high = hi
        while low < high {
            let mid = low + (high - low) / 2
            if predicate(mid) { high = mid } else { low = mid + 1 }
        }
        return predicate(low) ? low : nil
    }

    private static func fold(_ b: UInt8) -> UInt8 {
        (0x41...0x5A).contains(b) ? b | 0x20 : b
    }
}
