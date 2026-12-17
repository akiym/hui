// シェル統合の環境変数は Ghostty v1.4.0 src/termio/shell_integration.zig から移植(MIT、NOTICE 参照)
import Foundation
import HuiCore

#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

public struct ShellCommand: Equatable, Sendable {
    public var path: String
    public var argv: [String]
    public var env: [String: String]

    public init(path: String, argv: [String], env: [String: String]) {
        self.path = path
        self.argv = argv
        self.env = env
    }

    public static func make(
        command: [String]?, integration: ShellIntegration, env: [String: String],
        loginShell: String, home: String, fileExists: (String) -> Bool
    ) -> ShellCommand {
        let result: ShellCommand
        if let command, let first = command.first {
            result = ShellCommand(path: first, argv: command, env: env)
        } else {
            let base = (loginShell as NSString).lastPathComponent
            result = ShellCommand(path: loginShell, argv: ["-" + base], env: env)
        }
        guard integration != .none, let resources = env["GHOSTTY_RESOURCES_DIR"], !resources.isEmpty else {
            return result
        }
        // login shell の argv[0] は "-zsh" のように先頭に "-" が付くので、種別は path から決める
        let exe = (result.path as NSString).lastPathComponent
        guard let shell = resolve(integration, exe: exe, path: result.path) else { return result }
        let dir = resources + "/shell-integration"
        var out = result
        switch shell {
        case .zsh:
            let zdotdir = dir + "/zsh"
            guard fileExists(zdotdir) else { return result }
            if let old = out.env["ZDOTDIR"] { out.env["GHOSTTY_ZSH_ZDOTDIR"] = old }
            out.env["ZDOTDIR"] = zdotdir
        case .bash:
            guard let rewritten = bash(out, script: dir + "/bash/ghostty.bash", home: home, fileExists: fileExists)
            else {
                return result
            }
            out = rewritten
        case .fish, .elvish:
            guard fileExists(dir) else { return result }
            out.env["GHOSTTY_SHELL_INTEGRATION_XDG_DIR"] = dir
            let current = out.env["XDG_DATA_DIRS"] ?? "/usr/local/share:/usr/share"
            out.env["XDG_DATA_DIRS"] = current.isEmpty ? dir : dir + ":" + current
        case .detect, .none:
            return result
        }
        return out
    }

    public static func defaultLoginShell(environment: [String: String]) -> String {
        if let shell = environment["SHELL"], !shell.isEmpty { return shell }
        if let pw = getpwuid(getuid()), let sh = pw.pointee.pw_shell, sh.pointee != 0 {
            return String(cString: sh)
        }
        return "/bin/sh"
    }

    private static func resolve(_ integration: ShellIntegration, exe: String, path: String) -> ShellIntegration? {
        guard integration == .detect else { return integration }
        switch exe {
        case "bash":
            #if os(macOS)
            // Apple 製の bash 3.2 は ENV による POSIX 起動経路が無効で、注入できない
            if path == "/bin/bash" { return nil }
            #endif
            return .bash
        case "zsh": return .zsh
        case "fish": return .fish
        case "elvish": return .elvish
        default: return nil
        }
    }

    private static func bash(_ cmd: ShellCommand, script: String, home: String, fileExists: (String) -> Bool)
        -> ShellCommand?
    {
        var args = [cmd.argv[0], "--posix"]
        var inject = "1"
        var rcfile: String?
        var i = 1
        while i < cmd.argv.count {
            let arg = cmd.argv[i]
            i += 1
            if arg == "--posix" {
                return nil
            } else if arg == "--norc" {
                inject += " --norc"
            } else if arg == "--noprofile" {
                inject += " --noprofile"
            } else if arg == "--rcfile" || arg == "--init-file" {
                rcfile = i < cmd.argv.count ? cmd.argv[i] : nil
                i += 1
            } else if arg.count > 1, arg.hasPrefix("-"), !arg.hasPrefix("--") {
                if arg.contains("c") { return nil }
                args.append(arg)
            } else if arg == "-" || arg == "--" {
                args.append(contentsOf: cmd.argv[(i - 1)...])
                break
            } else {
                args.append(arg)
            }
        }
        guard fileExists(script) else { return nil }
        var out = cmd
        out.argv = args
        if let old = out.env["ENV"] { out.env["GHOSTTY_BASH_ENV"] = old }
        out.env["ENV"] = script
        out.env["GHOSTTY_BASH_INJECT"] = inject
        if let rcfile { out.env["GHOSTTY_BASH_RCFILE"] = rcfile }
        // POSIX モードの HISTFILE 既定は ~/.sh_history なので bash 本来の既定に戻す
        if out.env["HISTFILE"] == nil {
            out.env["HISTFILE"] = home + "/.bash_history"
            out.env["GHOSTTY_BASH_UNEXPORT_HISTFILE"] = "1"
        }
        return out
    }
}
