public struct CustomCommand: Equatable, Sendable {
    public var binding: Binding
    public var command: String

    public init(binding: Binding, command: String) {
        self.binding = binding
        self.command = command
    }
}

/// 音を鳴らす場面。huictl notify は done と同じ音
public enum SoundEvent: CaseIterable, Sendable {
    case blocked
    case done
}

public struct SoundConfig: Equatable, Sendable {
    public var enabled: Bool
    public var path: String?
    public var blockedPath: String?
    public var donePath: String?

    public init(enabled: Bool = false, path: String? = nil, blockedPath: String? = nil, donePath: String? = nil) {
        self.enabled = enabled
        self.path = path
        self.blockedPath = blockedPath
        self.donePath = donePath
    }

    /// 場面ごとの指定が無ければ path
    public func path(for event: SoundEvent) -> String? {
        switch event {
        case .blocked: blockedPath ?? path
        case .done: donePath ?? path
        }
    }
}

public struct SidePulseConfig: Equatable, Sendable {
    public var enabled: Bool
    /// nil なら /Volumes から探す
    public var path: String?
    public var brightness: Int

    public init(enabled: Bool = false, path: String? = nil, brightness: Int = 100) {
        self.enabled = enabled
        self.path = path
        self.brightness = brightness
    }
}

public enum ShellIntegration: String, Codable, Equatable, Sendable {
    case detect, none, zsh, bash, fish, elvish
}

public struct ShellConfig: Equatable, Sendable {
    /// nil なら login shell
    public var command: [String]?
    public var integration: ShellIntegration

    public init(command: [String]? = nil, integration: ShellIntegration = .detect) {
        self.command = command
        self.integration = integration
    }
}

public struct Config: Equatable, Sendable {
    public var keymap: Keymap
    public var commands: [CustomCommand]
    public var sound: SoundConfig
    public var shell: ShellConfig
    public var sidepulse: SidePulseConfig

    public init(
        keymap: Keymap, commands: [CustomCommand], sound: SoundConfig, shell: ShellConfig = ShellConfig(),
        sidepulse: SidePulseConfig = SidePulseConfig()
    ) {
        self.keymap = keymap
        self.commands = commands
        self.sound = sound
        self.shell = shell
        self.sidepulse = sidepulse
    }

    public static let `default` = Config(
        keymap: .default, commands: [], sound: SoundConfig(), shell: ShellConfig(),
        sidepulse: SidePulseConfig())
}

public enum ConfigError: Error, Equatable, CustomStringConvertible {
    case toml(String)
    case unknownAction(String)
    case invalidChord(key: String, reason: String)
    case duplicateChord(String)
    case prefixMustBeDirect
    case shell(String)
    case sidepulse(String)

    public var description: String {
        switch self {
        case .toml(let message): "TOML syntax error: \(message)"
        case .unknownAction(let name): "[keys] unknown action '\(name)'"
        case .invalidChord(let key, let reason): "[keys] \(key): invalid key binding (\(reason))"
        case .duplicateChord(let chord): "[keys] key '\(chord)' is bound to more than one action"
        case .prefixMustBeDirect: "[keys] prefix cannot start with 'prefix+'"
        case .shell(let message): "[shell] \(message)"
        case .sidepulse(let message): "[sidepulse] \(message)"
        }
    }
}
