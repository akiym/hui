// Ghostty v1.4.0 macos/Sources/Ghostty/Surface View/SurfaceView_AppKit.swift, OSSurfaceView.swift から移植(MIT)
import AppKit
import Carbon.HIToolbox
import GhosttyKit
import HuiCore
import os

private let logger = Logger(category: "ghostty")

extension SurfaceView {
    // MARK: - Keyboard

    override func keyDown(with event: NSEvent) {
        // 検索欄の Esc を押し続けると、ここへ移ったあとのキーリピートが端末の end_search に入ってしまう
        if swallowsEscapeUp, event.isARepeat, event.keyCode == UInt16(kVK_Escape) { return }
        if swallowsReturnRepeat, event.isARepeat,
            event.keyCode == UInt16(kVK_Return) || event.keyCode == UInt16(kVK_ANSI_KeypadEnter)
        {
            return
        }
        if routeKey(event) {
            // / や ? は startSearch で検索欄へフォーカスが移り、resignFirstResponder が集合を空にしている。ここで入れると次の本物の keyUp を捨ててしまう
            if window?.firstResponder === self {
                swallowedKeyCodes.insert(event.keyCode)
            }
            return
        }
        sendKey(event)
    }

    override func keyUp(with event: NSEvent) {
        if swallowsEscapeUp {
            swallowsEscapeUp = false
            if event.keyCode == UInt16(kVK_Escape) { return }
        }
        if event.keyCode == UInt16(kVK_Return) || event.keyCode == UInt16(kVK_ANSI_KeypadEnter) {
            swallowsReturnRepeat = false
        }
        if swallowedKeyCodes.remove(event.keyCode) != nil { return }
        sendKey(event)
    }

    override func flagsChanged(with event: NSEvent) {
        if routeKey(event) { return }
        sendKey(event)
    }

    /// interpretKeyEvents より前に呼ぶ。prefix で消費したキーが IME に渡ると変換中の文字に混ざるため。
    private func routeKey(_ event: NSEvent) -> Bool {
        // 変換中のキーは IME のものなので、prefix 待ちか copy mode でない限り横取りしない
        if markedText.length > 0, !((keyRouter?.isPrefixActive ?? false) || (keyRouter?.isCopyModeActive ?? false)) {
            return false
        }
        return keyRouter?.handle(event, from: self) ?? false
    }

    func sendKey(_ event: NSEvent) {
        switch event.type {
        case .keyDown:
            sendKeyDown(event)
        case .keyUp:
            _ = keyAction(GHOSTTY_ACTION_RELEASE, event: event)
        case .flagsChanged:
            sendFlagsChanged(event)
        default:
            break
        }
    }

    private func sendKeyDown(_ event: NSEvent) {
        guard let surface else {
            interpretKeyEvents([event])
            return
        }

        // option-as-alt などの設定に応じて、文字変換に使う修飾キーを libghostty に決めてもらう
        let translationModsGhostty = NSEvent.modifierFlags(
            from: ghostty_surface_key_translation_mods(surface, event.ghosttyMods))

        // デッドキーに効く隠しビットが modifierFlags にあるので、translationModsGhostty をそのまま使わず 4 つのフラグだけ差し替える
        var translationMods = event.modifierFlags
        for flag in [NSEvent.ModifierFlags.shift, .control, .option, .command] {
            if translationModsGhostty.contains(flag) {
                translationMods.insert(flag)
            } else {
                translationMods.remove(flag)
            }
        }

        // 修飾キーが変わらないなら元のイベントを使い回さないといけない。作り直すと韓国語入力などが壊れる(AppKit がイベントの同一性を見ているらしい)
        let translationEvent: NSEvent
        if translationMods == event.modifierFlags {
            translationEvent = event
        } else {
            translationEvent =
                NSEvent.keyEvent(
                    with: event.type,
                    location: event.locationInWindow,
                    modifierFlags: translationMods,
                    timestamp: event.timestamp,
                    windowNumber: event.windowNumber,
                    context: nil,
                    characters: event.characters(byApplyingModifiers: translationMods) ?? "",
                    charactersIgnoringModifiers: event.charactersIgnoringModifiers ?? "",
                    isARepeat: event.isARepeat,
                    keyCode: event.keyCode
                ) ?? event
        }

        let action = event.isARepeat ? GHOSTTY_ACTION_REPEAT : GHOSTTY_ACTION_PRESS

        keyTextAccumulator = []
        defer { keyTextAccumulator = nil }

        let markedTextBefore = markedText.length > 0

        // 入力ソースを切り替えるキー(かな/英数など)は端末に送らないため、前後でレイアウトを比べる
        let keyboardIdBefore: String? = markedTextBefore ? nil : KeyboardLayout.id

        // ここから先の interpretKeyEvents が doCommand を呼んでも再送しないようにする
        lastPerformKeyEvent = nil

        interpretKeyEvents([translationEvent])

        if !markedTextBefore && keyboardIdBefore != KeyboardLayout.id {
            return
        }

        syncPreedit(clearIfNeeded: markedTextBefore)

        // 変換前に marked text があったなら、今は消えていても composing とみなす。
        // 例: 日本語の変換中に backspace を押すと、変換を取り消すだけで確定済みの文字は消さない
        let composing = markedText.length > 0 || markedTextBefore

        // IME がキーの処理中に preedit を確定させた場合、確定文字列を別に送り、端末にも効くべきキーだけを再送する
        if markedTextBefore, let list = keyTextAccumulator, !list.isEmpty {
            for text in list {
                if Self.shouldSuppressComposingControlInput(text, composing: composing) {
                    continue
                }
                _ = committedTextAction(action, text: text)
            }

            if shouldReplayCommittedPreeditKey(translationEvent) {
                _ = keyAction(action, event: event, translationEvent: translationEvent, composing: false)
            }
            return
        }

        if let list = keyTextAccumulator, !list.isEmpty {
            for text in list {
                if Self.shouldSuppressComposingControlInput(text, composing: composing) {
                    continue
                }
                _ = keyAction(action, event: event, translationEvent: translationEvent, text: text)
            }
        } else {
            // 変換中に届いた生の control 文字(ctrl+h など)は IME のもので、端末に渡してはいけない
            if Self.shouldSuppressComposingControlInput(event.characters, composing: composing) {
                return
            }

            _ = keyAction(
                action,
                event: event,
                translationEvent: translationEvent,
                text: translationEvent.ghosttyCharacters,
                composing: composing)
        }
    }

    private func sendFlagsChanged(_ event: NSEvent) {
        let mod: UInt32
        switch event.keyCode {
        case 0x39: mod = GHOSTTY_MODS_CAPS.rawValue
        case 0x38, 0x3C: mod = GHOSTTY_MODS_SHIFT.rawValue
        case 0x3B, 0x3E: mod = GHOSTTY_MODS_CTRL.rawValue
        case 0x3A, 0x3D: mod = GHOSTTY_MODS_ALT.rawValue
        case 0x37, 0x36: mod = GHOSTTY_MODS_SUPER.rawValue
        default: return
        }

        if hasMarkedText() { return }

        let mods = event.ghosttyMods

        // 修飾ビットが立っていても、押されたのが反対側のキーなら「片方を離して反対側を押したまま」なので release になる
        var action = GHOSTTY_ACTION_RELEASE
        if mods.rawValue & mod != 0 {
            let sidePressed: Bool
            switch event.keyCode {
            case 0x3C:
                sidePressed = event.modifierFlags.rawValue & UInt(NX_DEVICERSHIFTKEYMASK) != 0
            case 0x3E:
                sidePressed = event.modifierFlags.rawValue & UInt(NX_DEVICERCTLKEYMASK) != 0
            case 0x3D:
                sidePressed = event.modifierFlags.rawValue & UInt(NX_DEVICERALTKEYMASK) != 0
            case 0x36:
                sidePressed = event.modifierFlags.rawValue & UInt(NX_DEVICERCMDKEYMASK) != 0
            default:
                sidePressed = true
            }

            if sidePressed {
                action = GHOSTTY_ACTION_PRESS
            }
        }

        _ = keyAction(action, event: event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard event.type == .keyDown else { return false }

        // C-/ などは first responder ではなく階層の先頭の view に届くことがあるので、フォーカスが無ければ触らない
        // key equivalent は first responder でなくても階層を辿って届くので、検索欄で打った ⌘V などを端末に奪わせない
        if !focused || window?.firstResponder !== self {
            return false
        }

        let equivalent: String
        switch event.charactersIgnoringModifiers {
        case "\r":
            // C-<return> がコンテキストメニューの key equivalent に取られないよう、そのまま端末に通す
            if !event.modifierFlags.contains(.control) {
                return false
            }
            equivalent = "\r"

        case "/":
            // C-/ は macOS がビープを鳴らすので C-_ として扱う
            if !event.modifierFlags.contains(.control)
                || !event.modifierFlags.isDisjoint(with: [.shift, .command, .option])
            {
                return false
            }
            equivalent = "_"

        default:
            // AppKit が作る timestamp 0 の合成イベント(Cmd+. の cancel から来る escape など)は扱わない
            if event.timestamp == 0 {
                return false
            }

            if !event.modifierFlags.contains(.command) && !event.modifierFlags.contains(.control) {
                lastPerformKeyEvent = nil
                return false
            }

            // メニューにも誰にも処理されずに戻ってきた command 付きイベントだけを keyDown で符号化する
            if let lastPerformKeyEvent {
                self.lastPerformKeyEvent = nil
                if lastPerformKeyEvent == event.timestamp {
                    equivalent = event.characters ?? ""
                    break
                }
            }

            lastPerformKeyEvent = event.timestamp
            return false
        }

        guard
            let finalEvent = NSEvent.keyEvent(
                with: .keyDown,
                location: event.locationInWindow,
                modifierFlags: event.modifierFlags,
                timestamp: event.timestamp,
                windowNumber: event.windowNumber,
                context: nil,
                characters: equivalent,
                charactersIgnoringModifiers: equivalent,
                isARepeat: event.isARepeat,
                keyCode: event.keyCode
            )
        else { return false }

        keyDown(with: finalEvent)
        return true
    }

    private func keyAction(
        _ action: ghostty_input_action_e,
        event: NSEvent,
        translationEvent: NSEvent? = nil,
        text: String? = nil,
        composing: Bool = false
    ) -> Bool {
        guard let surface else { return false }

        var key = event.ghosttyKey(action: action, translationMods: (translationEvent ?? event).ghosttyMods)
        key.composing = composing

        if let text = text?.keyEventText {
            return text.withCString { ptr in
                key.text = ptr
                return ghostty_surface_key(surface, key)
            }
        } else {
            return ghostty_surface_key(surface, key)
        }
    }

    private func shouldReplayCommittedPreeditKey(_ event: NSEvent) -> Bool {
        switch event.keyCode {
        case 0x7D, 0x7C, 0x7E:
            return true
        case 0x7B:
            // 韓国語 IME は確定後に caret をその場に残すので、修飾なしの左矢印は再送しない
            return !event.modifierFlags.isDisjoint(with: [.shift, .control, .option, .command])
        default:
            return false
        }
    }

    /// IME やディクテーションの確定文字列はペーストではなくタイプ入力として扱わせたいので key event として送る
    private func committedTextAction(_ action: ghostty_input_action_e, text: String) -> Bool {
        guard let surface else { return false }

        var key = ghostty_input_key_s()
        key.action = action
        key.keycode = 0
        key.text = nil
        key.composing = false
        key.mods = GHOSTTY_MODS_NONE
        key.consumed_mods = GHOSTTY_MODS_NONE
        key.unshifted_codepoint = 0

        return text.withCString { ptr in
            key.text = ptr
            return ghostty_surface_key(surface, key)
        }
    }

    private func syncPreedit(clearIfNeeded: Bool = true) {
        guard let surface else { return }

        if markedText.length > 0 {
            let str = markedText.string
            let len = str.utf8CString.count
            if len > 0 {
                str.withCString { ptr in
                    // utf8CString.count は終端の NUL を含む
                    ghostty_surface_preedit(surface, ptr, UInt(len - 1))
                }
            }
        } else if clearIfNeeded {
            ghostty_surface_preedit(surface, nil, 0)
        }
    }

    private static func shouldSuppressComposingControlInput(_ text: String?, composing: Bool) -> Bool {
        guard composing, let text else { return false }
        let scalars = text.unicodeScalars
        guard let scalar = scalars.first,
            scalars.index(after: scalars.startIndex) == scalars.endIndex
        else {
            return false
        }
        return scalar.value < 0x20
    }

    // MARK: - NSTextInputClient

    func hasMarkedText() -> Bool {
        markedText.length > 0
    }

    func markedRange() -> NSRange {
        guard markedText.length > 0 else { return NSRange() }
        return NSRange(location: 0, length: markedText.length)
    }

    func selectedRange() -> NSRange {
        guard let surface else { return NSRange() }
        var text = ghostty_text_s()
        guard ghostty_surface_read_selection(surface, &text) else { return NSRange() }
        defer { ghostty_surface_free_text(surface, &text) }
        return NSRange(location: Int(text.offset_start), length: Int(text.offset_len))
    }

    func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        switch string {
        case let v as NSAttributedString:
            markedText = NSMutableAttributedString(attributedString: v)
        case let v as String:
            markedText = NSMutableAttributedString(string: v)
        default:
            logger.warning("unknown marked text type")
        }

        // keyDown の外(変換中に入力ソースを切り替えたときなど)で来た場合は keyDown の後処理が走らないので、ここで preedit を反映する
        if keyTextAccumulator == nil {
            syncPreedit()
        }
    }

    func unmarkText() {
        if markedText.length > 0 {
            markedText.mutableString.setString("")
            syncPreedit()
        }
    }

    func validAttributesForMarkedText() -> [NSAttributedString.Key] {
        []
    }

    func attributedSubstring(forProposedRange range: NSRange, actualRange: NSRangePointer?) -> NSAttributedString? {
        guard let surface else { return nil }
        guard range.length > 0 else { return nil }

        // macOS は選択範囲と合わない範囲もよく要求してくるので、範囲によらず選択中のテキストを返す
        var text = ghostty_text_s()
        guard ghostty_surface_read_selection(surface, &text) else { return nil }
        defer { ghostty_surface_free_text(surface, &text) }
        guard let cText = text.text else { return nil }
        return NSAttributedString(string: String(cString: cText))
    }

    func characterIndex(for point: NSPoint) -> Int {
        0
    }

    func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect {
        guard let surface else {
            return NSRect(x: frame.origin.x, y: frame.origin.y, width: 0, height: 0)
        }

        let cell = cellSize
        var x: Double = 0
        var y: Double = 0
        var width: Double = Double(cell.width)
        var height: Double = Double(cell.height)
        ghostty_surface_ime_point(surface, &x, &y, &width, &height)

        // 文字を選んでいないとき幅があると、ディクテーションのマイク表示がずれる
        if range.length == 0, width > 0 {
            width = 0
            x += Double(cell.width) * Double(range.location + range.length)
        }

        // Ghostty は左上原点、AppKit は左下原点
        let viewRect = NSRect(
            x: x,
            y: Double(bounds.height) - y,
            width: width,
            height: max(height, Double(cell.height)))

        let winRect = convert(viewRect, to: nil)
        guard let window else { return winRect }
        return window.convertToScreen(winRect)
    }

    func insertText(_ string: Any, replacementRange: NSRange) {
        guard NSApp.currentEvent != nil else { return }

        var chars = ""
        switch string {
        case let v as NSAttributedString:
            chars = v.string
        case let v as NSString:
            if let lead = LeadSurrogate(v) {
                leadSurrogate = lead
                chars = ""
            } else if let trail = TrailSurrogate(v) {
                // Terminal.app と同じく、対になる lead が無い trail surrogate は捨てる
                chars = leadSurrogate?.encode(trail: trail) ?? ""
                leadSurrogate = nil
            } else {
                chars = v as String
                leadSurrogate = nil
            }
        default:
            return
        }

        // insertText が来たなら preedit は終わっている
        unmarkText()

        if var acc = keyTextAccumulator {
            acc.append(chars)
            keyTextAccumulator = acc
            return
        }

        if !chars.isEmpty {
            _ = committedTextAction(GHOSTTY_ACTION_PRESS, text: chars)
        }
    }

    /// 未実装の selector でビープが鳴るのを防ぎ、performKeyEquivalent から戻した command 付きキーをイベント系に再送する
    override func doCommand(by selector: Selector) {
        if let lastPerformKeyEvent,
            let current = NSApp.currentEvent,
            lastPerformKeyEvent == current.timestamp
        {
            NSApp.sendEvent(current)
        }
    }
}

/// 絵文字などが lead / trail surrogate に分かれて insertText に届くことがあるので、組み立て直すために覚えておく
struct LeadSurrogate {
    let char: UTF16Char

    init?(_ text: NSString) {
        guard text.length == 1 else { return nil }
        let char = text.character(at: 0)
        guard UTF16.isLeadSurrogate(char) else { return nil }
        self.char = char
    }

    func encode(trail: TrailSurrogate) -> String {
        String(decoding: [char, trail.char], as: UTF16.self)
    }
}

struct TrailSurrogate {
    let char: UTF16Char

    init?(_ text: NSString) {
        guard text.length == 1 else { return nil }
        let char = text.character(at: 0)
        guard UTF16.isTrailSurrogate(char) else { return nil }
        self.char = char
    }
}
