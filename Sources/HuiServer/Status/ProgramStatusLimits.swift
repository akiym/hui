import Foundation

public struct ProgramStatusReport: Equatable, Sendable {
    public var state: String
    public var id: String?
    public var kind: String?
    public var progress: Int?
    public var app: String?
    public var title: String?
    public var msg: String?

    package init(
        state: String, id: String? = nil, kind: String? = nil, progress: Int? = nil,
        app: String? = nil, title: String? = nil, msg: String? = nil
    ) {
        self.state = state
        self.id = id
        self.kind = kind
        self.progress = progress
        self.app = app
        self.title = title
        self.msg = msg
    }
}

/// huictl が送る前に断るための、OSC 7501 の値の上限(受け側の検証は libghostty-vt がする)
public enum ProgramStatusLimits {
    static let states = ["idle", "working", "done", "blocked", "error", "clear"]
    static let kinds = ["permission", "question", "auth"]
    static let maxAppBytes = 32
    static let maxTitleBytes = 192
    static let maxMsgBytes = 2048

    static func isValidApp(_ name: String) -> Bool {
        let bytes = name.utf8
        return !bytes.isEmpty && bytes.count <= maxAppBytes && bytes.allSatisfy(isNameByte)
    }

    private static func isNameByte(_ b: UInt8) -> Bool {
        switch b {
        case UInt8(ascii: "A")...UInt8(ascii: "Z"), UInt8(ascii: "a")...UInt8(ascii: "z"),
            UInt8(ascii: "0")...UInt8(ascii: "9"),
            UInt8(ascii: "_"), UInt8(ascii: "."), UInt8(ascii: "+"), UInt8(ascii: "-"):
            true
        default:
            false
        }
    }
}
