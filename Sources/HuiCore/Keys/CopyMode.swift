public enum CopyModeCommand: Equatable, Sendable {
    case left, right, up, down
    case lineStart, lineEnd
    case halfPageUp, halfPageDown, pageUp, pageDown
    case top, bottom
    case beginSelection, copyAndExit, cancel
    case searchForward, searchBackward, searchNext, searchPrevious
}

public enum CopyMode {
    public static let keyTable: [(KeyChord, CopyModeCommand)] = {
        let table: [(String, CopyModeCommand)] = [
            ("h", .left), ("left", .left), ("l", .right), ("right", .right),
            ("k", .up), ("up", .up), ("j", .down), ("down", .down),
            ("0", .lineStart), ("$", .lineEnd),
            ("ctrl+u", .halfPageUp), ("ctrl+d", .halfPageDown),
            ("ctrl+b", .pageUp), ("ctrl+f", .pageDown),
            ("g", .top), ("shift+g", .bottom),
            ("space", .beginSelection), ("v", .beginSelection),
            ("enter", .copyAndExit),
            ("q", .cancel), ("escape", .cancel),
            ("/", .searchForward), ("?", .searchBackward),
            ("n", .searchNext), ("shift+n", .searchPrevious),
        ]
        // 固定のリテラルなので失敗はプログラムミス。ここで落としてテストで気付けるようにする
        return table.map { (try! KeyChord.parse($0.0), $0.1) }  // swiftlint:disable:this force_try
    }()

    public static func command(for press: KeyPress) -> CopyModeCommand? {
        keyTable.first { $0.0.matches(press) }?.1
    }
}
