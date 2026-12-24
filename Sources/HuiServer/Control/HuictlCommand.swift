import Foundation

public enum PaneSelection: Equatable, Sendable {
    case environment, none
    case pane(UUID)
}

public struct NotifyOptions: Equatable, Sendable {
    public var title: String?
    public var subtitle: String?
    public var message: String?
    public var messageFromStdin = false
    public var words: [String] = []
    public var sound = true
    public var pane: PaneSelection = .environment
    public var command: [String]?

    public init() {}
}

public struct StatusOptions: Equatable, Sendable {
    public var state: String
    public var app = "script"
    public var message: String?
    public var messageFromStdin = false
    public var title: String?
    public var kind: String?
    public var progress: Int?
}

public struct SpawnOptions: Equatable, Sendable {
    public var dir: String
    public var agent: String
    public var title: String
    public var worktree: String?
    public var newSandbox = false
}

public struct HuictlUsageError: Error, Equatable {
    public var message: String
}

public enum HuictlCommand: Equatable, Sendable {
    case notify(NotifyOptions)
    case status(StatusOptions)
    case spawn(SpawnOptions)
    case help

    public static let usage = """
        usage: huictl notify [options] [MESSAGE...]
               huictl notify [options] -- COMMAND [ARG...]
               huictl status STATE [options]
               huictl spawn --dir DIR --agent claude --title TEXT [options] < PROMPT

        notify:
          -t, --title TEXT      title (default: Done; with -- see below)
          -s, --subtitle TEXT   subtitle (default: none)
          -m, --message TEXT    message; "-" reads stdin. Without --, the default is the
                                positional words joined by spaces; -m wins over the words
              --no-sound        do not play the notification sound
              --pane UUID|none  pane to attach the notification to
                                (default: $HUI_PANE, or none if it is unset)
          -- COMMAND [ARG...]   run COMMAND (no shell, PATH is searched), then notify and exit
                                with its exit code. If it was killed by SIGINT, SIGTERM,
                                SIGHUP or SIGPIPE, huictl kills itself with the same signal
                                after notifying; other signals give 128 + N.
                                If COMMAND cannot start, exits 127 (not found) or 126 (cannot
                                execute) without notifying. A failed notification never
                                changes the exit code.
                                default title: "<command> finished" on exit 0,
                                "<command> failed (exit N)" otherwise, or
                                "<command> failed (<SIGNAL>)" for a signal, e.g. SIGINT;
                                default message: the whole command line
          Title and subtitle are cut at 256 bytes, the message at 2048 bytes.

        status:
          STATE                 working | blocked | done | idle | error | clear
              --app NAME        app name (default: script; letters, digits and _.+-, 1 to 32 bytes)
          -m, --message TEXT    message, a single line; "-" reads stdin (trailing newlines
                                are dropped, any other newline is an error)
              --title TEXT      title, a single line
              --kind KIND       permission | question | auth (blocked only)
              --progress N      0 to 100 (working or blocked only)
          Writes an OSC 7501 report to /dev/tty. clear takes no other options.

        spawn:
              --dir DIR         absolute path of a directory sbxwrap already has a sandbox for
              --agent NAME      claude
              --title TEXT      name of the new space, a single line up to 80 bytes
              --worktree BRANCH run in the worktree of BRANCH
              --new-sandbox     tell the user that a sandbox will be created
          Asks the user to start a worker in a new space and waits for the answer. The
          prompt is read from stdin (up to 32768 bytes). hui runs "sbxwrap NAME --existing";
          no other command can be asked for. Called by sbxwrap --hui, in a hui pane.
          Exits 0 when started, 3 when denied, 1 when it failed. Stopping huictl
          withdraws the request.

        -h, --help              show this help (also: huictl help)
        """

    public static func parse(_ arguments: [String]) throws(HuictlUsageError) -> HuictlCommand {
        // `--` より後ろは実行するコマンドの引数なので、その中の -h は見ない
        let own = arguments.prefix { $0 != "--" }
        // 裸の help は先頭だけ。メッセージや値としての "help" を奪わない
        if arguments.first == "help" || own.contains(where: { $0 == "-h" || $0 == "--help" }) { return .help }
        var rest = arguments[...]
        guard let subcommand = rest.popFirst() else { throw HuictlUsageError(message: "missing subcommand") }
        switch subcommand {
        case "notify": return .notify(try parseNotify(rest))
        case "status": return .status(try parseStatus(rest))
        case "spawn": return .spawn(try parseSpawn(rest))
        default: throw HuictlUsageError(message: "unknown subcommand: \(subcommand)")
        }
    }

    private static func value(for option: String, from rest: inout ArraySlice<String>) throws(HuictlUsageError)
        -> String
    {
        guard let value = rest.popFirst() else { throw HuictlUsageError(message: "\(option) needs a value") }
        return value
    }

    private static func parseNotify(_ arguments: ArraySlice<String>) throws(HuictlUsageError) -> NotifyOptions {
        var rest = arguments
        var options = NotifyOptions()
        while let argument = rest.popFirst() {
            switch argument {
            case "-t", "--title": options.title = try value(for: argument, from: &rest)
            case "-s", "--subtitle": options.subtitle = try value(for: argument, from: &rest)
            case "-m", "--message":
                let text = try value(for: argument, from: &rest)
                if text == "-" {
                    options.messageFromStdin = true
                    options.message = nil
                } else {
                    options.message = text
                    options.messageFromStdin = false
                }
            case "--no-sound": options.sound = false
            case "--pane":
                let text = try value(for: argument, from: &rest)
                if text == "none" {
                    options.pane = .none
                } else if let id = UUID(uuidString: text) {
                    options.pane = .pane(id)
                } else {
                    throw HuictlUsageError(message: "--pane takes none or a pane UUID: \(text)")
                }
            case "--":
                if rest.isEmpty { throw HuictlUsageError(message: "-- needs a command") }
                if !options.words.isEmpty { throw HuictlUsageError(message: "words and -- cannot be combined") }
                if options.messageFromStdin { throw HuictlUsageError(message: "-m - and -- cannot be combined") }
                options.command = Array(rest)
                return options
            default:
                if argument.hasPrefix("-") { throw HuictlUsageError(message: "unknown option: \(argument)") }
                options.words.append(argument)
            }
        }
        return options
    }

    private static func parseStatus(_ arguments: ArraySlice<String>) throws(HuictlUsageError) -> StatusOptions {
        var rest = arguments
        var state: String?
        var app: String?
        var message: String?
        var fromStdin = false
        var title: String?
        var kind: String?
        var progress: Int?
        while let argument = rest.popFirst() {
            switch argument {
            case "--app": app = try value(for: argument, from: &rest)
            case "-m", "--message":
                let text = try value(for: argument, from: &rest)
                fromStdin = text == "-"
                message = fromStdin ? nil : text
            case "--title": title = try value(for: argument, from: &rest)
            case "--kind": kind = try value(for: argument, from: &rest)
            case "--progress":
                let text = try value(for: argument, from: &rest)
                guard let number = Int(text), (0...100).contains(number) else {
                    throw HuictlUsageError(message: "--progress takes 0 to 100: \(text)")
                }
                progress = number
            default:
                if argument.hasPrefix("-") { throw HuictlUsageError(message: "unknown option: \(argument)") }
                if state != nil { throw HuictlUsageError(message: "unexpected argument: \(argument)") }
                state = argument
            }
        }
        guard let state else { throw HuictlUsageError(message: "status needs a state") }
        guard ProgramStatusLimits.states.contains(state) else {
            throw HuictlUsageError(message: "unknown state: \(state)")
        }
        if let app {
            guard ProgramStatusLimits.isValidApp(app) else {
                throw HuictlUsageError(
                    message: "--app must be letters, digits and _.+- up to \(ProgramStatusLimits.maxAppBytes) bytes")
            }
        }
        if let kind {
            guard ProgramStatusLimits.kinds.contains(kind) else {
                throw HuictlUsageError(message: "unknown kind: \(kind)")
            }
            guard state == "blocked" else { throw HuictlUsageError(message: "--kind applies to blocked only") }
        }
        if progress != nil, state != "working", state != "blocked" {
            throw HuictlUsageError(message: "--progress applies to working or blocked only")
        }
        if state == "clear", app != nil || message != nil || fromStdin || title != nil || kind != nil || progress != nil
        {
            throw HuictlUsageError(message: "clear takes no other options")
        }
        var options = StatusOptions(state: state)
        if let app { options.app = app }
        options.message = message
        options.messageFromStdin = fromStdin
        options.title = title
        options.kind = kind
        options.progress = progress
        return options
    }

    private static func parseSpawn(_ arguments: ArraySlice<String>) throws(HuictlUsageError) -> SpawnOptions {
        var rest = arguments
        var dir: String?
        var agent: String?
        var title: String?
        var worktree: String?
        var newSandbox = false
        while let argument = rest.popFirst() {
            switch argument {
            case "--dir": dir = try value(for: argument, from: &rest)
            case "--agent": agent = try value(for: argument, from: &rest)
            case "--title": title = try value(for: argument, from: &rest)
            case "--worktree": worktree = try value(for: argument, from: &rest)
            case "--new-sandbox": newSandbox = true
            default: throw HuictlUsageError(message: "unexpected argument: \(argument)")
            }
        }
        guard let dir, let agent, let title else {
            throw HuictlUsageError(message: "spawn needs --dir, --agent and --title")
        }
        return SpawnOptions(dir: dir, agent: agent, title: title, worktree: worktree, newSandbox: newSandbox)
    }
}
