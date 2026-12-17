import Foundation

public enum NotifyText {
    public static let defaultTitle = "Done"

    public static func title(forCommand argv: [String], status: ExitStatus) -> String {
        let name = argv.first.map { ($0 as NSString).lastPathComponent } ?? ""
        switch status {
        case .exited(0): return "\(name) finished"
        case .exited(let code): return "\(name) failed (exit \(code))"
        case .signaled(let signal): return "\(name) failed (\(signalName(signal)))"
        }
    }

    /// シェルの終了コードだけが分かる(シグナルでの死は 128+N に畳まれて来る)。停止系のシグナルは失敗ではなく stopped とする
    public static func title(forFinishedCommand name: String?, exitCode: Int32?) -> String {
        let name = (name?.isEmpty == false) ? name! : "command"
        guard let exitCode else { return "\(name) ended" }
        if exitCode == 0 { return "\(name) finished" }
        if isStopped(exitCode: exitCode) { return "\(name) stopped" }
        return "\(name) failed (exit \(exitCode))"
    }

    /// 題名の stopped と同じ規則。終了コードが無い・0・停止系は失敗ではない
    public static func failed(forFinishedCommandExitCode exitCode: Int32?) -> Bool {
        guard let exitCode, exitCode != 0 else { return false }
        return !isStopped(exitCode: exitCode)
    }

    private static func isStopped(exitCode: Int32) -> Bool {
        [SIGTSTP, SIGSTOP, SIGTTIN, SIGTTOU].contains(where: { 128 + $0 == exitCode })
    }

    public static func message(forCommand argv: [String]) -> String {
        clean(argv.joined(separator: " "), maxBytes: NotifyRequest.maxBodyBytes)
    }

    /// 改行以外の制御文字(U+0000–U+001F、U+007F–U+009F)を落とし、maxBytes を超えたら文字境界で末尾を切る
    public static func clean(_ text: String, maxBytes: Int) -> String {
        var scalars = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 0x0A: scalars.append(scalar)
            case 0x00...0x1F, 0x7F...0x9F: continue
            default: scalars.append(scalar)
            }
        }
        var result = ""
        var bytes = 0
        for character in String(scalars) {
            let size = character.utf8.count
            if bytes + size > maxBytes { break }
            result.append(character)
            bytes += size
        }
        return result
    }

    public static func signalName(_ signal: Int32) -> String {
        switch signal {
        case SIGHUP: "SIGHUP"
        case SIGINT: "SIGINT"
        case SIGQUIT: "SIGQUIT"
        case SIGABRT: "SIGABRT"
        case SIGKILL: "SIGKILL"
        case SIGSEGV: "SIGSEGV"
        case SIGPIPE: "SIGPIPE"
        case SIGALRM: "SIGALRM"
        case SIGTERM: "SIGTERM"
        case SIGUSR1: "SIGUSR1"
        case SIGUSR2: "SIGUSR2"
        default: "signal \(signal)"
        }
    }

    /// 末尾の改行(\n と \r\n)をすべて落とす
    public static func trimmingTrailingNewlines(_ text: String) -> String {
        var result = Substring(text)
        // "\r\n" は 1 つの Character なので、Character 単位で見れば両方を同じに落とせる
        while let last = result.last, last == "\n" || last == "\r\n" {
            result = result.dropLast()
        }
        return String(result)
    }
}
