import Foundation

public enum ProgramStatusSequenceError: Error, Equatable {
    case invalidState(String)
    case invalidApp(String)
    case invalidKind(String)
    case invalidProgress(Int)
    case textTooLong(field: String, limit: Int)
    case controlCharacter(field: String)
}

/// OSC 7501(Program Status Protocol)の報告を組み立てる。受け側が捨てる値は送らずに断る
public enum ProgramStatusSequence {
    public static func encode(_ report: ProgramStatusReport) throws(ProgramStatusSequenceError) -> Data {
        guard ProgramStatusLimits.states.contains(report.state) else {
            throw .invalidState(report.state)
        }
        var fields = ["state=\(report.state)"]

        if let app = report.app {
            guard ProgramStatusLimits.isValidApp(app) else { throw .invalidApp(app) }
            fields.append("app=\(app)")
        }
        // scanner は kind を blocked、progress を working / blocked のときしか読まない
        if report.state == "blocked", let kind = report.kind {
            guard ProgramStatusLimits.kinds.contains(kind) else { throw .invalidKind(kind) }
            fields.append("kind=\(kind)")
        }
        if report.state == "working" || report.state == "blocked", let progress = report.progress {
            guard (0...100).contains(progress) else { throw .invalidProgress(progress) }
            fields.append("progress=\(progress)")
        }
        if let title = try text(report.title, field: "title", limit: ProgramStatusLimits.maxTitleBytes) {
            fields.append("title=\(title)")
        }
        if let msg = try text(report.msg, field: "msg", limit: ProgramStatusLimits.maxMsgBytes) {
            fields.append("msg=\(msg)")
        }

        return Data("\u{1B}]7501;\(fields.joined(separator: ":"))\u{1B}\\".utf8)
    }

    /// 空の文字列は scanner が「無い」ものとして扱うので出さない
    private static func text(_ value: String?, field: String, limit: Int) throws(ProgramStatusSequenceError) -> String?
    {
        guard let value, !value.isEmpty else { return nil }
        guard value.utf8.count <= limit else { throw .textTooLong(field: field, limit: limit) }
        // 改行も制御文字として断る(scanner の decodeText と同じ範囲)
        guard !value.unicodeScalars.contains(where: { $0.value < 0x20 || (0x7F...0x9F).contains($0.value) }) else {
            throw .controlCharacter(field: field)
        }
        var encoded = Data(value.utf8).base64EncodedString()
        while encoded.hasSuffix("=") { encoded.removeLast() }
        return encoded
    }
}
