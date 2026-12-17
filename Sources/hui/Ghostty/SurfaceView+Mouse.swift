// Ghostty v1.4.0 macos/Sources/Ghostty/Surface View/SurfaceView_AppKit.swift, OSSurfaceView.swift から移植(MIT)
import AppKit
import GhosttyKit
import HuiCore

extension SurfaceView {
    // MARK: - Drop

    static let dropTypes: [NSPasteboard.PasteboardType] = [.string, .fileURL]

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        guard let types = sender.draggingPasteboard.types,
            !Set(types).isDisjoint(with: Self.dropTypes)
        else { return [] }
        // コピーにするとカーソルに + が付き、ファイルを動かすのではなく貼ると分かる
        return .copy
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        // mouseDown と違い、ドロップではフォーカスを動かさない
        pasteDropped(from: sender.draggingPasteboard)
    }

    /// 貼る文字列が取れて surface があれば true。貼るのは次のランループ
    func pasteDropped(from pasteboard: NSPasteboard) -> Bool {
        guard surface != nil, let text = Clipboard.pasteString(from: pasteboard) else { return false }
        // ドラッグの操作を終えてから貼る(Ghostty.app と同じ)
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let surface = self?.surface else { return }
                text.withCString { ptr in
                    ghostty_surface_paste_text(surface, ptr, UInt(text.utf8.count))
                }
            }
        }
        return true
    }

    // MARK: - Cursor

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: currentCursor)
    }

    func setCursor(for shape: ghostty_action_mouse_shape_e) {
        let next: NSCursor
        switch shape {
        case GHOSTTY_MOUSE_SHAPE_DEFAULT: next = .arrow
        case GHOSTTY_MOUSE_SHAPE_TEXT: next = .iBeam
        case GHOSTTY_MOUSE_SHAPE_GRAB: next = .openHand
        case GHOSTTY_MOUSE_SHAPE_GRABBING: next = .closedHand
        case GHOSTTY_MOUSE_SHAPE_POINTER: next = .pointingHand
        case GHOSTTY_MOUSE_SHAPE_W_RESIZE: next = .resizeLeft
        case GHOSTTY_MOUSE_SHAPE_E_RESIZE: next = .resizeRight
        case GHOSTTY_MOUSE_SHAPE_N_RESIZE: next = .resizeUp
        case GHOSTTY_MOUSE_SHAPE_S_RESIZE: next = .resizeDown
        case GHOSTTY_MOUSE_SHAPE_NS_RESIZE: next = .resizeUpDown
        case GHOSTTY_MOUSE_SHAPE_EW_RESIZE: next = .resizeLeftRight
        case GHOSTTY_MOUSE_SHAPE_VERTICAL_TEXT: next = .iBeamCursorForVerticalLayout
        case GHOSTTY_MOUSE_SHAPE_CONTEXT_MENU: next = .contextualMenu
        case GHOSTTY_MOUSE_SHAPE_CROSSHAIR: next = .crosshair
        case GHOSTTY_MOUSE_SHAPE_NOT_ALLOWED: next = .operationNotAllowed
        default: return
        }
        currentCursor = next
        window?.invalidateCursorRects(for: self)
        // cursor rect はマウスが動くまで反映されないので、上にいるなら即座に切り替える
        if mouseOverSurface {
            next.set()
        }
    }

    // MARK: - Mouse

    override func mouseDown(with event: NSEvent) {
        onFocus?(paneID)
        let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        draggingPane = mods.contains([.option, .command]) && !mods.contains(.control)
        if draggingPane {
            onPaneDrag?(.began(paneID, event.locationInWindow))
            return
        }
        guard let surface else { return }
        _ = ghostty_surface_mouse_button(surface, GHOSTTY_MOUSE_PRESS, GHOSTTY_MOUSE_LEFT, event.ghosttyMods)
    }

    override func mouseUp(with event: NSEvent) {
        // ドラッグ中の移動と離しは PaneAreaView が monitor で追う。タブが切り替わるとこの view は隠れ、届かなくなるため
        if draggingPane {
            draggingPane = false
            return
        }
        guard let surface else { return }
        _ = ghostty_surface_mouse_button(surface, GHOSTTY_MOUSE_RELEASE, GHOSTTY_MOUSE_LEFT, event.ghosttyMods)
    }

    override func otherMouseDown(with event: NSEvent) {
        guard let surface else { return }
        _ = ghostty_surface_mouse_button(
            surface, GHOSTTY_MOUSE_PRESS, Self.mouseButton(event.buttonNumber), event.ghosttyMods)
    }

    override func otherMouseUp(with event: NSEvent) {
        guard let surface else { return }
        _ = ghostty_surface_mouse_button(
            surface, GHOSTTY_MOUSE_RELEASE, Self.mouseButton(event.buttonNumber), event.ghosttyMods)
    }

    override func rightMouseDown(with event: NSEvent) {
        guard let surface else { return super.rightMouseDown(with: event) }
        if ghostty_surface_mouse_button(surface, GHOSTTY_MOUSE_PRESS, GHOSTTY_MOUSE_RIGHT, event.ghosttyMods) {
            return
        }
        super.rightMouseDown(with: event)
    }

    override func rightMouseUp(with event: NSEvent) {
        guard let surface else { return super.rightMouseUp(with: event) }
        if ghostty_surface_mouse_button(surface, GHOSTTY_MOUSE_RELEASE, GHOSTTY_MOUSE_RIGHT, event.ghosttyMods) {
            return
        }
        super.rightMouseUp(with: event)
    }

    override func mouseEntered(with event: NSEvent) {
        mouseOverSurface = true
        super.mouseEntered(with: event)
        guard let surface else { return }

        // mouseExited で -1/-1 にしているので、入り直したら位置を戻さないとマウスレポートが止まったままになる
        let pos = convert(event.locationInWindow, from: nil)
        ghostty_surface_mouse_pos(surface, Double(pos.x), Double(bounds.height - pos.y), event.ghosttyMods)
    }

    override func mouseExited(with event: NSEvent) {
        mouseOverSurface = false
        guard let surface else { return }

        // ドラッグ中は外に出ても mouseDragged が届くので、ここで位置を無効化してはいけない
        if NSEvent.pressedMouseButtons != 0 {
            return
        }

        // 負の座標で viewport の外に出たことを伝える
        ghostty_surface_mouse_pos(surface, -1, -1, event.ghosttyMods)
    }

    override func mouseMoved(with event: NSEvent) {
        guard let surface else { return }
        // AppKit は左下原点、Ghostty は左上原点
        let pos = convert(event.locationInWindow, from: nil)
        ghostty_surface_mouse_pos(surface, Double(pos.x), Double(bounds.height - pos.y), event.ghosttyMods)
    }

    override func mouseDragged(with event: NSEvent) {
        if draggingPane {
            return
        }
        mouseMoved(with: event)
    }

    override func rightMouseDragged(with event: NSEvent) {
        mouseMoved(with: event)
    }

    override func otherMouseDragged(with event: NSEvent) {
        mouseMoved(with: event)
    }

    override func scrollWheel(with event: NSEvent) {
        guard let surface else { return }

        var x = Double(event.scrollingDeltaX)
        var y = Double(event.scrollingDeltaY)
        let precision = event.hasPreciseScrollingDeltas
        if precision {
            // Ghostty 本家の体感値に合わせた 2 倍速
            x *= 2
            y *= 2
        }

        // ghostty_input_scroll_mods_t は packed struct: bit0 が precision、bit1-3 が momentum
        var mods: ghostty_input_scroll_mods_t = precision ? 1 : 0
        mods |= ghostty_input_scroll_mods_t(Self.momentum(event.momentumPhase).rawValue) << 1
        ghostty_surface_mouse_scroll(surface, x, y, mods)
    }

    private static func mouseButton(_ buttonNumber: Int) -> ghostty_input_mouse_button_e {
        // NSEvent の buttonNumber: 0=左, 1=右, 2=中, 3=戻る(ボタン 8), 4=進む(ボタン 9)
        switch buttonNumber {
        case 0: return GHOSTTY_MOUSE_LEFT
        case 1: return GHOSTTY_MOUSE_RIGHT
        case 2: return GHOSTTY_MOUSE_MIDDLE
        case 3: return GHOSTTY_MOUSE_EIGHT
        case 4: return GHOSTTY_MOUSE_NINE
        case 5: return GHOSTTY_MOUSE_SIX
        case 6: return GHOSTTY_MOUSE_SEVEN
        case 7: return GHOSTTY_MOUSE_FOUR
        case 8: return GHOSTTY_MOUSE_FIVE
        case 9: return GHOSTTY_MOUSE_TEN
        case 10: return GHOSTTY_MOUSE_ELEVEN
        default: return GHOSTTY_MOUSE_UNKNOWN
        }
    }

    private static func momentum(_ phase: NSEvent.Phase) -> ghostty_input_mouse_momentum_e {
        switch phase {
        case .began: return GHOSTTY_MOUSE_MOMENTUM_BEGAN
        case .stationary: return GHOSTTY_MOUSE_MOMENTUM_STATIONARY
        case .changed: return GHOSTTY_MOUSE_MOMENTUM_CHANGED
        case .ended: return GHOSTTY_MOUSE_MOMENTUM_ENDED
        case .cancelled: return GHOSTTY_MOUSE_MOMENTUM_CANCELLED
        case .mayBegin: return GHOSTTY_MOUSE_MOMENTUM_MAY_BEGIN
        default: return GHOSTTY_MOUSE_MOMENTUM_NONE
        }
    }
}
