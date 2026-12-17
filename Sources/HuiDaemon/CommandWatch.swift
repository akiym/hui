/// シェルが OSC 133 で知らせる、コマンドの実行の始まりと終わり
enum ShellEvent: Equatable {
    case commandStart
    case commandEnd(exitCode: Int32?)
}

struct FinishedCommand: Equatable {
    var name: String?
    var exitCode: Int32?
}

/// pane で走っているコマンドと、それが終わったら通知する指定の状態
struct CommandWatch: Equatable {
    private(set) var running = false
    private struct Watched: Equatable { var name: String? }
    private var watched: Watched?

    var isWatching: Bool { watched != nil }

    enum ArmResult: Equatable {
        case armed
        case alreadyArmed
        case refused(String)
    }

    mutating func apply(_ event: ShellEvent) -> FinishedCommand? {
        switch event {
        case .commandStart:
            running = true
            return nil
        case .commandEnd(let exitCode):
            running = false
            guard let watched else { return nil }
            self.watched = nil
            return FinishedCommand(name: watched.name, exitCode: exitCode)
        }
    }

    mutating func arm(name: String?) -> ArmResult {
        guard running else { return .refused("no command is running") }
        guard !isWatching else { return .alreadyArmed }
        watched = Watched(name: name)
        return .armed
    }

    mutating func disarm() -> Bool {
        defer { watched = nil }
        return isWatching
    }
}
