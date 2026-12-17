import AppKit
import HuiCore

@MainActor
final class KeyRouter {
    private let session: Session
    private var state = KeyRouterState()

    init(session: Session) {
        self.session = session
    }

    var isPrefixActive: Bool { state.prefixActive }
    var isCopyModeActive: Bool { state.copyModeActive }

    func enterCopyMode() { state.enterCopyMode() }
    func exitCopyMode() { state.exitCopyMode() }

    func cancelPrefix() {
        state.cancelPrefix()
    }

    /// true を返したイベントは呼び出し側で端末へ送らない。
    func handle(_ event: NSEvent, from _: SurfaceView) -> Bool {
        let press = Self.keyPress(from: event)
        switch state.resolve(press, keymap: session.config.keymap) {
        case .forward:
            return false
        case .enterPrefix:
            return true
        case .ignore:
            // prefix 待ちでない修飾キー単体まで止めると、libghostty が修飾キーの状態を追えなくなる
            return !(press.isModifierOnly && !state.prefixActive)
        case .sendPrefix:
            return false
        case .copy(let command):
            session.performCopyMode(command)
            return true
        case .action(let action):
            session.perform(action)
            return true
        }
    }

    static func keyPress(from event: NSEvent) -> KeyPress {
        let flags = event.modifierFlags
        var modifiers: Set<Modifier> = []
        if flags.contains(.control) { modifiers.insert(.ctrl) }
        if flags.contains(.option) { modifiers.insert(.alt) }
        if flags.contains(.shift) { modifiers.insert(.shift) }
        if flags.contains(.command) { modifiers.insert(.cmd) }

        let isModifierOnly = event.type == .flagsChanged
        // flagsChanged の NSEvent は characters を読むと例外を投げる
        return KeyPress(
            modifiers: modifiers,
            characters: isModifierOnly ? "" : (event.characters ?? ""),
            charactersIgnoringModifiers: isModifierOnly ? "" : (event.charactersIgnoringModifiers ?? ""),
            namedKey: isModifierOnly ? nil : NamedKey(macKeyCode: event.keyCode),
            isModifierOnly: isModifierOnly,
            unshiftedCharacters: isModifierOnly ? "" : (event.characters(byApplyingModifiers: []) ?? ""))
    }
}
