public enum DragReorder {
    /// 各要素の中心座標(並び順)に対し、position がどの隙間にあるかを 0...count で返す。
    public static func insertionIndex(centers: [Double], position: Double) -> Int {
        centers.filter { $0 < position }.count
    }

    /// 隙間の位置(削除前の添字)を、掴んだ要素を取り除いた後の添字に直す。並びが変わらない位置なら nil。
    public static func destination(insertion: Int, source: Int) -> Int? {
        if insertion == source || insertion == source + 1 { return nil }
        return insertion > source ? insertion - 1 : insertion
    }
}
