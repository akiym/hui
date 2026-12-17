import Foundation
import HuiCore

/// hui が surface の env_vars に入れ、hui-attach が起動時に読む接続情報
public struct AttachEnvironment: Equatable, Sendable {
    public static let socketKey = "HUI_ATTACH_SOCKET"
    public static let paneKey = "HUI_ATTACH_PANE"
    public static let cwdKey = "HUI_ATTACH_CWD"
    public static let commandKey = "HUI_ATTACH_COMMAND"
    public static let integrationKey = "HUI_ATTACH_SHELL_INTEGRATION"

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        return encoder
    }()

    public var socketPath: String
    public var pane: UUID
    public var cwd: String
    public var command: [String]?
    public var integration: ShellIntegration

    public init(socketPath: String, pane: UUID, cwd: String, command: [String]?, integration: ShellIntegration) {
        self.socketPath = socketPath
        self.pane = pane
        self.cwd = cwd
        self.command = command
        self.integration = integration
    }

    /// command は JSON 配列の文字列にする。nil なら入れない
    public func environmentVariables() -> [String: String] {
        var variables = [
            Self.socketKey: socketPath,
            Self.paneKey: pane.uuidString,
            Self.cwdKey: cwd,
            Self.integrationKey: integration.rawValue,
        ]
        if let command, let data = try? Self.encoder.encode(command), let json = String(data: data, encoding: .utf8) {
            variables[Self.commandKey] = json
        }
        return variables
    }

    /// 読んだキーは成否にかかわらず取り除く。シェルの環境に HUI_ATTACH_* を漏らさないため
    public static func parse(_ environment: inout [String: String]) -> AttachEnvironment? {
        let socket = environment.removeValue(forKey: socketKey)
        let pane = environment.removeValue(forKey: paneKey)
        let cwd = environment.removeValue(forKey: cwdKey)
        let command = environment.removeValue(forKey: commandKey)
        let integration = environment.removeValue(forKey: integrationKey)

        guard let socket, !socket.isEmpty, let pane, let paneID = UUID(uuidString: pane),
            let cwd, !cwd.isEmpty, let integration, let shellIntegration = ShellIntegration(rawValue: integration)
        else { return nil }
        var arguments: [String]?
        if let command {
            guard let decoded = try? JSONDecoder().decode([String].self, from: Data(command.utf8)) else { return nil }
            arguments = decoded
        }
        return AttachEnvironment(
            socketPath: socket, pane: paneID, cwd: cwd, command: arguments, integration: shellIntegration)
    }
}
