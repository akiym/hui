// 既定のキーは herdr の src/config/keybinds.rs から移植し、prefix と分割・改名を tmux に寄せた(Apache-2.0、NOTICE 参照)
public struct Keymap: Equatable, Sendable {
    public var prefix: KeyChord
    public var bindings: [Binding: Action]

    public init(prefix: KeyChord, bindings: [Binding: Action]) {
        self.prefix = prefix
        self.bindings = bindings
    }

    public static let `default`: Keymap = {
        let table: [(String, Action)] =
            [
                ("c", .newTab), ("shift+x", .closeTab), ("n", .nextTab), ("p", .previousTab),
                ("comma", .renameTab),
                ("%", .splitVertical), ("\"", .splitHorizontal), ("x", .closePane),
                ("h", .focusPaneLeft), ("j", .focusPaneDown), ("k", .focusPaneUp), ("l", .focusPaneRight),
                ("{", .swapPanePrevious), ("}", .swapPaneNext),
                ("z", .zoom),
                ("shift+n", .newWorkspace), ("shift+w", .renameWorkspace), ("shift+d", .closeWorkspace),
                ("[", .copyMode),
                ("w", .notifyWhenDone),
                ("shift+k", .previousAgent), ("shift+j", .nextAgent),
            ] + (1...9).map { ("\($0)", Action.switchTab($0)) }
        var bindings: [Binding: Action] = [:]
        // 固定のリテラルなので失敗はプログラムミス。ここで落としてテストで気付けるようにする
        // swiftlint:disable force_try
        for (text, action) in table {
            bindings[.prefixed(try! KeyChord.parse(text))] = action
        }
        bindings[.direct(try! KeyChord.parse("cmd+e"))] = .commandPalette
        bindings[.direct(try! KeyChord.parse("cmd+shift+e"))] = .agentPalette
        return Keymap(prefix: try! KeyChord.parse("ctrl+t"), bindings: bindings)
        // swiftlint:enable force_try
    }()
}

public enum KeyResolution: Equatable, Sendable {
    case forward, enterPrefix
    case action(Action)
    case sendPrefix, ignore
    case copy(CopyModeCommand)
}

public struct KeyRouterState: Equatable, Sendable {
    public private(set) var prefixActive = false
    public private(set) var copyModeActive = false

    public init() {}

    public mutating func enterCopyMode() {
        prefixActive = false
        copyModeActive = true
    }

    public mutating func exitCopyMode() {
        copyModeActive = false
    }

    public mutating func cancelPrefix() {
        prefixActive = false
    }

    public mutating func resolve(_ press: KeyPress, keymap: Keymap) -> KeyResolution {
        // 修飾キー単体の押下で prefix 待ちを解除すると shift+x のような操作ができなくなる
        if press.isModifierOnly { return .ignore }

        if copyModeActive {
            if press.modifiers.contains(.cmd) { return .forward }
            guard let command = CopyMode.command(for: press) else { return .ignore }
            if command == .copyAndExit || command == .cancel { copyModeActive = false }
            return .copy(command)
        }

        if prefixActive {
            prefixActive = false
            for (binding, action) in keymap.bindings {
                if case .prefixed(let chord) = binding, chord.matches(press) { return .action(action) }
            }
            return keymap.prefix.matches(press) ? .sendPrefix : .ignore
        }

        for (binding, action) in keymap.bindings {
            if case .direct(let chord) = binding, chord.matches(press) { return .action(action) }
        }
        if keymap.prefix.matches(press) {
            prefixActive = true
            return .enterPrefix
        }
        return .forward
    }
}
