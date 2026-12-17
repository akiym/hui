// Ghostty v1.4.0 macos/Sources/Ghostty/Surface View/SurfaceView_AppKit.swift, OSSurfaceView.swift から移植(MIT)
import AppKit
import Carbon.HIToolbox
import Combine
import GhosttyKit
import HuiCore

extension SurfaceView {
    // MARK: - Copy mode

    private var scrollbackTotal: Int {
        if let scrollbar { return scrollbar.total }
        guard let surface else { return 0 }
        return Int(ghostty_surface_size(surface).rows)
    }

    private func readScrollbackBytes() -> [UInt8]? {
        guard let surface else { return nil }
        var text = ghostty_text_s()
        let selection = ghostty_selection_s(
            top_left: ghostty_point_s(
                tag: GHOSTTY_POINT_SCREEN,
                coord: GHOSTTY_POINT_COORD_TOP_LEFT,
                x: 0,
                y: 0),
            bottom_right: ghostty_point_s(
                tag: GHOSTTY_POINT_SCREEN,
                coord: GHOSTTY_POINT_COORD_BOTTOM_RIGHT,
                x: 0,
                y: 0),
            rectangle: false)
        guard ghostty_surface_read_text(surface, selection, &text) else { return nil }
        defer { ghostty_surface_free_text(surface, &text) }
        guard let cText = text.text else { return [] }
        return Array(UnsafeRawBufferPointer(start: UnsafeRawPointer(cText), count: Int(text.text_len)))
    }

    private func prefixLength(column: Int, row: Int, viewportTop top: inout Int, rectangle: Bool = false) -> Int? {
        guard let surface else { return nil }
        let rows = Int(ghostty_surface_size(surface).rows)
        let wantTop = min(row, max(0, scrollbackTotal - rows))
        if wantTop != top {
            // EXACT の y は tag に関わらず viewport の行数で clamp されるので、
            // スクロールバックの行は viewport に入れてからでないと読めない
            guard sendBindingAction("scroll_to_row:\(wantTop)", warnOnFailure: true) else { return nil }
            top = wantTop
        }
        guard row >= top else { return nil }
        return viewportPrefixLength(column: column, viewportRow: row - top, rectangle: rectangle)
    }

    private func viewportPrefixLength(column: Int, viewportRow: Int, rectangle: Bool = false) -> Int? {
        guard let surface else { return nil }
        var text = ghostty_text_s()
        let selection = ghostty_selection_s(
            top_left: ghostty_point_s(
                tag: GHOSTTY_POINT_SCREEN,
                coord: GHOSTTY_POINT_COORD_TOP_LEFT,
                x: 0,
                y: 0),
            bottom_right: ghostty_point_s(
                tag: GHOSTTY_POINT_VIEWPORT,
                coord: GHOSTTY_POINT_COORD_EXACT,
                x: UInt32(column),
                y: UInt32(viewportRow)),
            rectangle: rectangle)
        guard ghostty_surface_read_text(surface, selection, &text) else { return nil }
        defer { ghostty_surface_free_text(surface, &text) }
        return Int(text.text_len)
    }

    /// surface が無ければ false
    @discardableResult
    func enterCopyMode() -> Bool {
        guard let surface else { return false }
        clearSelection()
        sendBindingAction("scroll_to_bottom", warnOnFailure: true)
        var x: Double = 0
        var y: Double = 0
        var width: Double = 0
        var height: Double = 0
        ghostty_surface_ime_point(surface, &x, &y, &width, &height)
        let size = ghostty_surface_size(surface)
        let cell = cellSize
        let cursor = CopyModeCursor(
            imeX: x, imeY: y,
            cellWidth: Double(cell.width), cellHeight: Double(cell.height),
            columns: Int(size.columns), rows: Int(size.rows))
        copyMode = CopyModeState(cursor: cursor)
        copyCursorFrame = cursor.frame.cgRect
        onCopyCursorChanged?()
        return true
    }

    func performCopyMode(_ command: CopyModeCommand) {
        guard var state = copyMode else { return }
        switch command {
        case .copyAndExit:
            if let surface, ghostty_surface_has_selection(surface) {
                sendBindingAction("copy_to_clipboard", warnOnFailure: true)
            }
            exitCopyMode()
        case .cancel:
            exitCopyMode()
        case .beginSelection where !state.anchored:
            state.anchored = true
            copyMode = state
            seedSelection(at: state.cursor)
            copyCursorFrame = nil
            onCopyCursorChanged?()
        case .beginSelection:
            break
        case .searchForward, .searchBackward:
            guard !state.anchored else { return }
            state.searchDirection = command == .searchForward ? .forward : .backward
            if searchState == nil { state.searchOpened = true }
            copyMode = state
            startSearch(needle: "")
        case .searchNext:
            guard !state.anchored else { return }
            navigateSearch(.next)
        case .searchPrevious:
            guard !state.anchored else { return }
            navigateSearch(.previous)
        default:
            if state.anchored {
                sendBindingAction("adjust_selection:\(Self.adjustSelectionDirection(command))", warnOnFailure: false)
            } else {
                if let action = state.cursor.move(command) {
                    sendBindingAction(action, warnOnFailure: true)
                }
                state.lastJump = nil
                copyMode = state
                copyCursorFrame = state.cursor.frame.cgRect
                onCopyCursorChanged?()
            }
        }
    }

    func exitCopyMode() {
        guard let state = copyMode else { return }
        if state.searchOpened {
            endSearch()
        }
        clearSelection()
        sendBindingAction("scroll_to_bottom", warnOnFailure: false)
        copyMode = nil
        copyCursorFrame = nil
        onCopyCursorChanged?()
    }

    private static func adjustSelectionDirection(_ command: CopyModeCommand) -> String {
        switch command {
        case .left: "left"
        case .right: "right"
        case .up: "up"
        case .down: "down"
        case .lineStart: "beginning_of_line"
        case .lineEnd: "end_of_line"
        case .halfPageUp, .pageUp: "page_up"
        case .halfPageDown, .pageDown: "page_down"
        case .top: "home"
        case .bottom: "end"
        case .beginSelection, .copyAndExit, .cancel,
            .searchForward, .searchBackward, .searchNext, .searchPrevious:
            ""
        }
    }

    private func seedSelection(at cursor: CopyModeCursor) {
        guard let surface else { return }
        clearSelection()
        // shift 付きにするのは、マウス報告中のアプリでも端末側の選択として扱わせるため。
        // 最後に (-1, -1) へ戻すのは mouseExited と同じで、以後の mouseMoved が選択を伸ばさないようにするため
        let mods = ghostty_input_mods_e(rawValue: GHOSTTY_MODS_SHIFT.rawValue)
        ghostty_surface_mouse_pos(surface, cursor.pressX, cursor.pressY, mods)
        _ = ghostty_surface_mouse_button(surface, GHOSTTY_MOUSE_PRESS, GHOSTTY_MOUSE_LEFT, mods)
        ghostty_surface_mouse_pos(surface, cursor.dragX, cursor.dragY, mods)
        _ = ghostty_surface_mouse_button(surface, GHOSTTY_MOUSE_RELEASE, GHOSTTY_MOUSE_LEFT, mods)
        // shift を残すと、次のイベントまで libghostty の mouse.mods に残りスクロールが shift 付きになりうる
        ghostty_surface_mouse_pos(surface, -1, -1, NSEvent.ghosttyMods(NSEvent.modifierFlags))
    }

    // 選択を消す C API が無く、単発クリックは prompt click を踏むので、preedit で selection-clear-on-typing を発火させる。
    // 変換中に preedit を触ると変換が壊れるので markedText があれば何もしない
    private func clearSelection() {
        guard let surface, markedText.length == 0, ghostty_surface_has_selection(surface) else { return }
        " ".withCString { ghostty_surface_preedit(surface, $0, 1) }
        ghostty_surface_preedit(surface, nil, 0)
    }

    // MARK: - Search

    func startSearch(needle: String) {
        if let searchState {
            if !needle.isEmpty {
                searchState.needle = needle
            }
            searchState.requestFocus()
            return
        }
        let state = SearchState(needle: needle)
        let actions = SearchBarActions(
            next: { [weak self] in self?.navigateSearch(.next) },
            previous: { [weak self] in self?.navigateSearch(.previous) },
            close: { [weak self] in self?.endSearch() },
            escape: { [weak self] in self?.searchBarDidPressEscape() },
            focused: { [weak self] in self?.searchBarDidFocus() })
        searchState = state
        searchBar = SearchBarHostingView(state: state, actions: actions, owner: self)
        subscribeNeedle(state)
        onSearchBarChanged?()
        // 別の hosting view にある TextField は @FocusState だけでは AppKit のフォーカスが移らないことがあるので、
        // バーをウィンドウに置いたあとで hosting view を first responder にし、SwiftUI に入力欄を選ばせる
        if let searchBar, searchBar.window != nil {
            searchBar.window?.makeFirstResponder(searchBar)
        }
    }

    private func subscribeNeedle(_ state: SearchState) {
        // search_selection では最初から検索語が入っているので、それは送る。空の初期値は送らない
        searchNeedleCancellable = state.$needle
            .dropFirst(state.needle.isEmpty ? 1 : 0)
            .removeDuplicates()
            .map { needle -> AnyPublisher<String, Never> in
                if needle.isEmpty || needle.count >= 3 {
                    return Just(needle).eraseToAnyPublisher()
                }
                return Just(needle)
                    .delay(for: .milliseconds(300), scheduler: DispatchQueue.main)
                    .eraseToAnyPublisher()
            }
            .switchToLatest()
            .sink { [weak self] needle in
                self?.sendBindingAction("search:\(needle)", warnOnFailure: false)
            }
    }

    func endSearch() {
        // libghostty は検索が無くても端末の Esc のたびに END_SEARCH を送ってくる
        guard searchState != nil else { return }
        // 別ペインにフォーカスがあるときに × で閉じた場合、ここで奪うと Session のフォーカスと打鍵先がずれる
        let hadFocus = searchBar.map { (window?.firstResponder as? NSView)?.isDescendant(of: $0) == true } ?? false
        searchNeedleCancellable = nil
        searchState = nil
        searchBar = nil
        // 同じ copy mode の間に後から開いた ⌘F のバーを q で閉じてしまわないように
        if copyMode != nil { copyMode?.searchOpened = false }
        sendBindingAction("end_search", warnOnFailure: false)
        onSearchBarChanged?()
        if hadFocus {
            window?.makeFirstResponder(self)
        }
    }

    func setSearchTotal(_ total: Int) {
        searchState?.total = total >= 0 ? UInt(total) : nil
    }

    func setSearchSelected(_ selected: Int) {
        searchState?.selected = selected >= 0 ? UInt(selected) : nil
    }

    func navigateSearch(_ direction: SearchDirection) {
        if copyMode != nil {
            jumpToMatch(direction)
            return
        }
        switch direction {
        case .next: sendBindingAction("navigate_search:next", warnOnFailure: false)
        case .previous: sendBindingAction("navigate_search:previous", warnOnFailure: false)
        }
    }

    private func jumpToMatch(_ relative: SearchDirection) {
        guard var state = copyMode, !state.anchored, let needle = searchState?.needle, !needle.isEmpty, let surface
        else { return }
        let direction = relative == .next ? state.searchDirection : state.searchDirection.opposite
        let size = ghostty_surface_size(surface)
        let columns = Int(size.columns)
        let rows = Int(size.rows)
        let total = scrollbackTotal
        guard total > 0, columns > 0 else { return }

        let occurrences: [Int]
        if let cache = state.cache, cache.needle == needle, cache.total == total {
            occurrences = cache.occurrences
        } else {
            guard let text = readScrollbackBytes() else { return }
            occurrences = CopyModeSearch.occurrences(of: Array(needle.utf8), in: text)
            state.cache = (needle, total, occurrences)
            // 一致が無くても保存し、Enter や n の連打でスクロールバックを読み直さないようにする
            copyMode = state
        }

        let c = state.cursor.column
        let r = state.cursor.row
        let current: Int
        if let last = state.lastJump, last.column == c, last.row == r {
            current = direction == .forward ? last.offset + 1 : last.offset
        } else {
            // scrollbar の通知は直前のジャンプの scroll_to_row より古いことがあるので、絶対行ではなく viewport 座標で読む
            switch direction {
            case .forward:
                current = viewportPrefixLength(column: c, viewportRow: r) ?? 0
            case .backward:
                if c > 0 {
                    current = viewportPrefixLength(column: c - 1, viewportRow: r) ?? 0
                } else if r > 0 {
                    current = viewportPrefixLength(column: columns - 1, viewportRow: r - 1, rectangle: true) ?? 0
                } else {
                    current = max(0, (viewportPrefixLength(column: c, viewportRow: r) ?? 0) - 1)
                }
            }
        }
        guard let m = CopyModeSearch.next(in: occurrences, from: current, direction: direction) else { return }

        // 同じ理由で今の viewport 先頭は信じず、最初の読み出しで必ず scroll_to_row させる
        var top = -1
        var failed = false
        // 行末が spacer_head(全角文字が収まらず次の行へ送られたときの空きセル)だと、矩形でない読み出しは終端を次の行の全角文字へ進める。
        // 行の判定に使う最終列の読み出しは矩形にして、次の行の先頭文字が前の行に数えられないようにする
        let foundRow = CopyModeSearch.lowerBound(0, total - 1) { y in
            guard let p = prefixLength(column: columns - 1, row: y, viewportTop: &top, rectangle: true) else {
                failed = true
                return false
            }
            return p > m
        }
        guard !failed, let row = foundRow else { return }

        let want = max(0, row - rows / 2)
        guard sendBindingAction("scroll_to_row:\(want)", warnOnFailure: true) else { return }
        // total は描画側の通知由来で新しい出力に遅れうるが、viewport の読み出しは実際の状態を見る
        let foundViewportRow = CopyModeSearch.lowerBound(0, rows - 1) { y in
            guard let p = viewportPrefixLength(column: columns - 1, viewportRow: y, rectangle: true) else {
                failed = true
                return false
            }
            return p > m
        }
        guard !failed, let viewportRow = foundViewportRow else { return }
        // viewport を match の行に中央寄せしたのに先頭行にあるのは、total が実際より大きい(clear や prune の直後)ときの誤配置
        if rows > 1, want > 0, viewportRow == 0 { return }
        let foundViewportColumn = CopyModeSearch.lowerBound(0, columns - 1) { x in
            guard let p = viewportPrefixLength(column: x, viewportRow: viewportRow) else {
                failed = true
                return false
            }
            return p > m
        }
        guard !failed else { return }
        state.cursor.place(column: foundViewportColumn ?? 0, row: viewportRow)
        state.lastJump = (state.cursor.column, state.cursor.row, m)
        copyMode = state
        copyCursorFrame = state.cursor.frame.cgRect
        onCopyCursorChanged?()

        if let searchBar, (window?.firstResponder as? NSView)?.isDescendant(of: searchBar) == true {
            // 入力欄で押した Return の keyUp が端末に届くと、kitty の report-events では pty に書かれ末尾へスクロールする
            if let keyCode = NSApp.pressedKeyCode,
                keyCode == UInt16(kVK_Return) || keyCode == UInt16(kVK_ANSI_KeypadEnter)
            {
                swallowNextKeyUp(keyCode: keyCode)
            }
            window?.makeFirstResponder(self)
        }
    }

    func searchBarDidPressEscape() {
        swallowNextKeyUp(keyCode: UInt16(kVK_Escape))
        if searchState?.needle.isEmpty == true {
            endSearch()
        } else {
            window?.makeFirstResponder(self)
        }
    }

    /// 押下を端末が受けていないキーの離しを 1 回だけ捨てる。Return / Esc はリピートも止める
    func swallowNextKeyUp(keyCode: UInt16) {
        switch Int(keyCode) {
        case kVK_Return, kVK_ANSI_KeypadEnter:
            swallowedKeyCodes.insert(keyCode)
            swallowsReturnRepeat = true
        case kVK_Escape:
            swallowsEscapeUp = true
        default:
            swallowedKeyCodes.insert(keyCode)
        }
    }

    func searchBarDidFocus() {
        onSearchBarFocus?(paneID)
    }
}
