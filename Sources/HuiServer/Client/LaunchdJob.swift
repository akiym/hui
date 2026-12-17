import Foundation
import HuiCore

#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

public enum LaunchdJob {
    static let labelPrefix = "\(Hui.bundleIdentifier).huid."
    package static let paneLabelPrefix = "\(Hui.bundleIdentifier).pane."

    static func fnv1a64(_ bytes: some Sequence<UInt8>) -> UInt64 {
        var h: UInt64 = 0xcbf2_9ce4_8422_2325
        for b in bytes {
            h ^= UInt64(b)
            h = h &* 0x0000_0100_0000_01b3
        }
        return h
    }

    /// 状態ディレクトリごとにジョブ群を区別するための短い識別子。末尾の `/` や symlink の差で変わらないよう正規化してから取る
    package static func stateHash(of directory: URL) -> String {
        let path = directory.standardizedFileURL.resolvingSymlinksInPath().path
        let hex = String(fnv1a64(path.utf8), radix: 16)
        return String(repeating: "0", count: max(0, 16 - hex.count)) + hex
    }

    static func prefix(stateHash: String) -> String {
        labelPrefix + stateHash + "."
    }

    static func label(stateHash: String, pid: pid_t, nanos: UInt64) -> String {
        prefix(stateHash: stateHash) + "\(pid).\(nanos)"
    }

    /// 同じ状態ディレクトリの huid のペインのジョブだけが持つ prefix
    package static func panePrefix(stateHash: String) -> String {
        paneLabelPrefix + stateHash + "."
    }

    package static func paneLabel(stateHash: String, pid: pid_t, nanos: UInt64) -> String {
        panePrefix(stateHash: stateHash) + "\(pid).\(nanos)"
    }

    /// `<prefix><pid>.<nanos>` 形の label から pid を取り出す。形が違えば nil
    package static func pid(ofLabel label: String, prefix: String) -> pid_t? {
        guard label.hasPrefix(prefix) else { return nil }
        let parts = label.dropFirst(prefix.count).split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 2,
            parts.allSatisfy({ !$0.isEmpty && $0.allSatisfy { $0.isASCII && $0.isNumber } })
        else { return nil }
        return pid_t(parts[0])
    }

    static func label(ofPlistFileName name: String) -> String? {
        guard name.hasSuffix(".plist") else { return nil }
        return String(name.dropLast(".plist".count))
    }

    static func plist(label: String, executable: URL, paths: ServerPaths) -> String {
        plist(
            label: label,
            arguments: [executable.path, "--detach", "--state-dir", paths.directory.path],
            environment: [:], standardOutPath: paths.log.path, standardErrorPath: paths.log.path)
    }

    /// ペインの環境変数はトークンを含みうるので plist には入れない(`launchctl print` で見える)
    package static func panePlist(label: String, arguments: [String], logPath: String) -> String {
        plist(
            label: label, arguments: arguments, environment: [:], standardOutPath: logPath, standardErrorPath: logPath)
    }

    static func plist(
        label: String, arguments: [String], environment: [String: String],
        standardOutPath: String, standardErrorPath: String
    ) -> String {
        let args = arguments.map { "    <string>\(xmlEscaped($0))</string>\n" }.joined()
        var env = ""
        if !environment.isEmpty {
            // 辞書の順序は不定なので、出力を決定的にするためキーでソートする
            let entries = environment.sorted { $0.key < $1.key }.map {
                "    <key>\(xmlEscaped($0.key))</key>\n    <string>\(xmlEscaped($0.value))</string>\n"
            }.joined()
            env = "  <key>EnvironmentVariables</key>\n  <dict>\n\(entries)  </dict>\n"
        }
        return """
            <?xml version="1.0" encoding="UTF-8"?>
            <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
            <plist version="1.0">
            <dict>
              <key>Label</key>
              <string>\(xmlEscaped(label))</string>
              <key>ProgramArguments</key>
              <array>
            \(args)  </array>
            \(env)  <key>RunAtLoad</key>
              <true/>
              <key>KeepAlive</key>
              <false/>
              <key>ProcessType</key>
              <string>Interactive</string>
              <key>StandardOutPath</key>
              <string>\(xmlEscaped(standardOutPath))</string>
              <key>StandardErrorPath</key>
              <string>\(xmlEscaped(standardErrorPath))</string>
            </dict>
            </plist>

            """
    }

    /// `launchctl list` のうち、prefix で始まる label をすべて(PID の有無を問わない)
    package static func labels(in listOutput: String, prefix: String) -> [String] {
        jobs(in: listOutput, prefix: prefix).map { String($0.label) }
    }

    /// `launchctl list` のうち、prefix で始まる label と、動いていればその PID
    package static func runningPIDs(in listOutput: String, prefix: String) -> [(label: String, pid: pid_t?)] {
        jobs(in: listOutput, prefix: prefix).map { (String($0.label), pid_t($0.pid)) }
    }

    /// `launchctl list` の行(PID、終了コード、label のタブ区切り)のうち、label が prefix で始まるもの。動いていないジョブの PID は `-`
    private static func jobs(in listOutput: String, prefix: String) -> [(pid: Substring, label: Substring)] {
        listOutput.split(separator: "\n").compactMap { line in
            let cols = line.split(separator: "\t", omittingEmptySubsequences: false)
            guard cols.count >= 3, cols[2].hasPrefix(prefix) else { return nil }
            return (cols[0], cols[2])
        }
    }

    /// `launchctl print` のトップレベル(タブ 1 つ)の `pid = N`。endpoints 配下の入れ子は拾わない
    static func printedPID(_ printOutput: String) -> pid_t? {
        printedInteger(printOutput, key: "pid").flatMap { pid_t(exactly: $0) }
    }

    static func printedLastExitCode(_ printOutput: String) -> Int32? {
        printedInteger(printOutput, key: "last exit code").flatMap { Int32(exactly: $0) }
    }

    private static func printedInteger(_ output: String, key: String) -> Int? {
        let head = "\t\(key) = "
        for line in output.split(separator: "\n") where line.hasPrefix(head) {
            // 新しい launchctl は `78: EX_CONFIG` のように数値の後ろに説明を付ける
            let value = line.dropFirst(head.count)
            let sign = value.hasPrefix("-") ? "-" : ""
            let digits = value.dropFirst(sign.count).prefix { $0.isASCII && $0.isNumber }
            return Int(sign + digits)
        }
        return nil
    }

    /// XML 1.0 に書けない文字(タブと改行以外の制御文字、DEL、U+FFFE / U+FFFF)を名前か値に含む環境変数を除く。
    /// plist に入れると全体が不正になり、`LESS_TERMCAP_md` のような ESC 入りの値が普通のシェルにある
    static func plistSafeEnvironment(_ environment: [String: String]) -> [String: String] {
        func isSafe(_ s: String) -> Bool {
            s.unicodeScalars.allSatisfy { u in
                switch u.value {
                case 0x09, 0x0A: true
                case 0x00...0x1F, 0x7F, 0xFFFE, 0xFFFF: false
                default: true
                }
            }
        }
        return environment.filter { isSafe($0.key) && isSafe($0.value) }
    }

    /// `launchctl list` のうち、自分の prefix で PID が無い(= 終わって残っているだけの)ジョブの label
    static func staleLabels(in listOutput: String, prefix: String) -> [String] {
        jobs(in: listOutput, prefix: prefix).filter { $0.pid == "-" }.map { String($0.label) }
    }

    static func xmlEscaped(_ s: String) -> String {
        var out = ""
        for c in s {
            switch c {
            case "&": out += "&amp;"
            case "<": out += "&lt;"
            case ">": out += "&gt;"
            case "\"": out += "&quot;"
            default: out.append(c)
            }
        }
        return out
    }
}
