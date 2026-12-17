// [keys] と [[keys.command]] の設定名は herdr の src/config/keybinds.rs から移植(Apache-2.0、NOTICE 参照)
import Foundation
import TOMLDecoder

private enum StringOrList: Decodable {
    case one(String)
    case many([String])

    init(from decoder: Decoder) throws {
        // 配列は単一値コンテナでは読めないので、文字列で失敗したときだけ unkeyed で読み直す
        if let value = try? decoder.singleValueContainer().decode(String.self) {
            self = .one(value)
        } else {
            var container = try decoder.unkeyedContainer()
            var values: [String] = []
            while !container.isAtEnd { values.append(try container.decode(String.self)) }
            self = .many(values)
        }
    }

    var values: [String] {
        switch self {
        case .one(let value): [value]
        case .many(let values): values
        }
    }
}

private struct DynamicKey: CodingKey {
    var stringValue: String
    var intValue: Int? { nil }
    init(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { nil }
}

private struct RawCommand: Decodable {
    var key: String
    var command: String
}

private struct RawKeys: Decodable {
    var prefix: String?
    var commands: [RawCommand] = []
    var actions: [(name: String, values: [String])] = []

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: DynamicKey.self)
        // 辞書の列挙順は不定なので、エラーの報告が安定するよう名前順に処理する
        for key in container.allKeys.sorted(by: { $0.stringValue < $1.stringValue }) {
            switch key.stringValue {
            case "prefix": prefix = try container.decode(String.self, forKey: key)
            case "command": commands = try container.decode([RawCommand].self, forKey: key)
            default: actions.append((key.stringValue, try container.decode(StringOrList.self, forKey: key).values))
            }
        }
    }
}

private struct RawSound: Decodable {
    var enabled: Bool?
    var path: String?
    var blockedPath: String?
    var donePath: String?

    enum CodingKeys: String, CodingKey {
        case enabled, path
        case blockedPath = "blocked_path"
        case donePath = "done_path"
    }
}

private struct RawSidePulse: Decodable {
    var enabled: Bool?
    var path: String?
    var brightness: Int?
}

private struct RawShell: Decodable {
    var command: [String]?
    var integration: String?
}

private struct RawConfig: Decodable {
    var keys: RawKeys?
    var sound: RawSound?
    var shell: RawShell?
    var sidepulse: RawSidePulse?
}

public enum ConfigLoader {
    public static func load(toml: String) throws(ConfigError) -> Config {
        let raw: RawConfig
        do {
            raw = try TOMLDecoder().decode(RawConfig.self, from: toml)
        } catch {
            throw .toml(String(describing: error))
        }

        var keymap = Keymap.default
        var commands: [CustomCommand] = []

        if let keys = raw.keys {
            if let text = keys.prefix {
                let binding = try parse(text, key: "prefix")
                guard case .direct(let chord) = binding else { throw .prefixMustBeDirect }
                keymap.prefix = chord
            }

            var added: [(Binding, Action)] = []
            for (name, values) in keys.actions {
                guard let action = Action.parse(name: name) else { throw .unknownAction(name) }
                if case .switchTab = action {
                    keymap.bindings = keymap.bindings.filter { if case .switchTab = $0.value { false } else { true } }
                    for text in values {
                        guard text.contains("1..9") else {
                            throw .invalidChord(key: name, reason: "switch_tab must contain 1..9")
                        }
                        for n in 1...9 {
                            added.append(
                                (
                                    try parse(text.replacingOccurrences(of: "1..9", with: String(n)), key: name),
                                    .switchTab(n)
                                ))
                        }
                    }
                } else {
                    keymap.bindings = keymap.bindings.filter { $0.value != action }
                    for text in values { added.append((try parse(text, key: name), action)) }
                }
            }
            for (index, command) in keys.commands.enumerated() {
                let binding = try parse(command.key, key: "command")
                commands.append(CustomCommand(binding: binding, command: command.command))
                added.append((binding, .command(index)))
            }

            for (binding, action) in added {
                if let existing = keymap.bindings[binding], existing != action {
                    throw .duplicateChord(describe(binding))
                }
                keymap.bindings[binding] = action
            }
        }

        let sound = SoundConfig(
            enabled: raw.sound?.enabled ?? false, path: raw.sound?.path,
            blockedPath: raw.sound?.blockedPath, donePath: raw.sound?.donePath)

        var shell = ShellConfig()
        if let rawShell = raw.shell {
            if let command = rawShell.command {
                guard !command.isEmpty else { throw .shell("command must not be empty") }
                guard !command.contains(where: \.isEmpty) else {
                    throw .shell("command must not contain empty strings")
                }
                // huid は posix_spawn で PATH を探さずに起動する
                guard command[0].hasPrefix("/") else { throw .shell("command must be an absolute path") }
                shell.command = command
            }
            if let name = rawShell.integration {
                guard let integration = ShellIntegration(rawValue: name) else {
                    throw .shell("unknown integration '\(name)'")
                }
                shell.integration = integration
            }
        }

        var sidepulse = SidePulseConfig()
        if let rawSidePulse = raw.sidepulse {
            if let path = rawSidePulse.path {
                guard path.hasPrefix("/") else { throw .sidepulse("path must be an absolute path") }
                sidepulse.path = path
            }
            if let brightness = rawSidePulse.brightness {
                guard (1...100).contains(brightness) else { throw .sidepulse("brightness must be 1..100") }
                sidepulse.brightness = brightness
            }
            sidepulse.enabled = rawSidePulse.enabled ?? false
        }
        return Config(keymap: keymap, commands: commands, sound: sound, shell: shell, sidepulse: sidepulse)
    }

    private static func parse(_ text: String, key: String) throws(ConfigError) -> Binding {
        do {
            return try Binding.parse(text)
        } catch {
            throw .invalidChord(key: key, reason: String(describing: error))
        }
    }

    private static func describe(_ binding: Binding) -> String {
        switch binding {
        case .prefixed(let chord): "prefix+\(chord.description)"
        case .direct(let chord): chord.description
        }
    }
}
