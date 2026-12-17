import Foundation

#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

public enum StatusCommand {
    /// 戻り値は終了コード。ttyPath が開けなければ 1、値が組み立てられなければ 2
    public static func run(
        _ options: StatusOptions, ttyPath: String = "/dev/tty",
        readStdin: () -> String, stderr: (String) -> Void
    ) -> Int32 {
        let message =
            options.messageFromStdin
            ? NotifyText.trimmingTrailingNewlines(readStdin())
            : options.message
        let report = ProgramStatusReport(
            state: options.state, id: nil, kind: options.kind, progress: options.progress,
            app: options.app, title: options.title, msg: message)
        let sequence: Data
        do {
            sequence = try ProgramStatusSequence.encode(report)
        } catch {
            stderr("huictl: \(describe(error))\n")
            return 2
        }

        switch send(sequence, ttyPath: ttyPath) {
        case .written: return 0
        case .noTerminal:
            stderr("huictl: no controlling terminal\n")
            return 1
        case .writeFailed:
            stderr("huictl: cannot write to the terminal\n")
            return 1
        }
    }

    enum WriteResult { case written, noTerminal, writeFailed }

    /// 開いた tty の fd を `beforeWrite` に渡す。false を返すと書かずに .noTerminal で戻る
    static func send(_ sequence: Data, ttyPath: String, beforeWrite: (Int32) -> Bool = { _ in true }) -> WriteResult {
        // O_APPEND は tty には効かない。通常ファイルを tty に見立てるテストで working と clear が重ならないようにするため
        let fd = open(ttyPath, O_WRONLY | O_APPEND | O_CLOEXEC)
        guard fd >= 0 else { return .noTerminal }
        defer { close(fd) }
        guard beforeWrite(fd) else { return .noTerminal }
        let ok = sequence.withUnsafeBytes { (raw: UnsafeRawBufferPointer) -> Bool in
            guard let base = raw.baseAddress else { return true }
            var offset = 0
            while offset < raw.count {
                let n = write(fd, base + offset, raw.count - offset)
                if n > 0 {
                    offset += n
                    continue
                }
                if n < 0 && errno == EINTR { continue }
                return false
            }
            return true
        }
        return ok ? .written : .writeFailed
    }

    private static func describe(_ error: ProgramStatusSequenceError) -> String {
        switch error {
        case .invalidState(let value): return "invalid state: \(value)"
        case .invalidApp(let value): return "invalid app name: \(value)"
        case .invalidKind(let value): return "invalid kind: \(value)"
        case .invalidProgress(let value): return "invalid progress: \(value) (expected 0-100)"
        case .textTooLong(let field, let limit): return "\(field) exceeds \(limit) bytes"
        case .controlCharacter(let field): return "\(field) contains a control character"
        }
    }
}
