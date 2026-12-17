// Ghostty v1.4.0 macos/Sources/Ghostty/Ghostty.App.swift, macos/Sources/Helpers/Extensions/NSPasteboard+Extension.swift から移植(MIT)
import AppKit
import GhosttyKit
import HuiCore
import os

private let logger = Logger(category: "ghostty")

@MainActor
enum Clipboard {
    private static let textMime = "text/plain"

    static func read(
        _ userdata: UnsafeMutableRawPointer?,
        location: ghostty_clipboard_e,
        state: UnsafeMutableRawPointer?,
        mimes: UnsafePointer<UnsafePointer<CChar>?>?,
        mimesLen: Int,
        list: Bool
    ) -> ghostty_clipboard_read_result_e {
        guard let userdata, location == GHOSTTY_CLIPBOARD_STANDARD else {
            return GHOSTTY_CLIPBOARD_READ_UNSUPPORTED
        }
        let view = Unmanaged<SurfaceView>.fromOpaque(userdata).takeUnretainedValue()
        guard let surface = view.surface else { return GHOSTTY_CLIPBOARD_READ_UNSUPPORTED }

        var wantsText = false
        if let mimes {
            for i in 0..<mimesLen {
                guard let ptr = mimes[i] else { continue }
                if ClipboardMime.isText(String(cString: ptr)) {
                    wantsText = true
                }
            }
        }

        let string = pasteString(from: .general)
        let text = wantsText ? string : nil
        let available = (list && string != nil) ? [textMime] : []

        if text == nil && !list {
            return GHOSTTY_CLIPBOARD_READ_UNAVAILABLE
        }

        complete(surface, text: text, available: available, state: state)
        return GHOSTTY_CLIPBOARD_READ_STARTED
    }

    static func pasteItems(from pasteboard: NSPasteboard) -> [PasteItem] {
        (pasteboard.pasteboardItems ?? []).compactMap { item -> PasteItem? in
            // Finder のコピーは 1 つの item にファイル URL とファイル名の文字列を両方載せる。
            // 名前ではなくフルパスを貼りたいので、ファイル URL を先に見る
            if let path = filePath(of: item) {
                return .file(path: path)
            }
            return item.string(forType: .string).map { .text($0) }
        }
    }

    static func pasteString(from pasteboard: NSPasteboard) -> String? {
        let items = pasteItems(from: pasteboard)
        if let text = PasteText.join(items) { return text }

        // 制御文字を含むパスのファイルを断った。⌘V でもドロップでも何も貼られず見た目に変化が無いので、音で知らせる
        var refused: [String] = []
        for case .file(let path) in items where PasteText.containsControlCharacters(path) {
            refused.append(path)
        }
        if !refused.isEmpty {
            NSSound.beep()
            // debugDescription なら、見えない制御文字が \n や \u{1B} の形でログに残る
            let shown = refused.map { $0.debugDescription }.joined(separator: " ")
            logger.warning("refusing to paste files whose path contains control characters: \(shown, privacy: .public)")
        }
        return nil
    }

    private static func filePath(of item: NSPasteboardItem) -> String? {
        guard let plist = item.propertyList(forType: .fileURL),
            let url = NSURL(pasteboardPropertyList: plist, ofType: .fileURL),
            url.isFileURL
        else { return nil }
        // ファイル参照 URL(file:///.file/id=…)の path は端末で使えないので、ふつうのパスの URL に直す。直せなければそのまま
        return (url.filePathURL ?? (url as URL)).path
    }

    static func confirmRead(
        _ userdata: UnsafeMutableRawPointer?,
        confirm: UnsafePointer<ghostty_clipboard_confirm_s>?,
        state: UnsafeMutableRawPointer?,
        request: ghostty_clipboard_request_e
    ) {
        guard let userdata else { return }
        let view = Unmanaged<SurfaceView>.fromOpaque(userdata).takeUnretainedValue()
        guard let surface = view.surface else { return }
        guard let confirm else {
            ghostty_surface_deny_clipboard_request(surface, state)
            return
        }
        guard let prompt = prompt(for: request) else {
            ghostty_surface_deny_clipboard_request(surface, state)
            return
        }

        let c = confirm.pointee
        var summaries: [ClipboardContentSummary] = []
        if let contents = c.contents {
            for i in 0..<c.contents_len {
                let entry = contents[i]
                guard let mimePtr = entry.mime else { continue }
                let mime = String(cString: mimePtr)
                summaries.append(
                    ClipboardContentSummary(
                        mime: mime,
                        byteCount: entry.len,
                        text: ClipboardMime.isText(mime) ? decode(entry) : nil))
            }
        }
        var available: [String] = []
        if let availablePtrs = c.available {
            for i in 0..<c.available_len {
                guard let ptr = availablePtrs[i] else { continue }
                available.append(String(cString: ptr))
            }
        }
        let text = summaries.first(where: { !($0.text ?? "").isEmpty })?.text
        let preview = ClipboardPrompt.preview(summaries)

        // 確認中の要求があるうちに次を受けると、runModal の中で次の block が走ってアラートが際限なく重なる
        guard view.clipboardPromptPending == nil else {
            logger.info(
                "denying clipboard request while another is pending: \(String(describing: prompt), privacy: .public)")
            ghostty_surface_deny_clipboard_request(surface, state)
            return
        }
        view.clipboardPromptPending = .confirm(state: state)

        // このコールバックは app の tick の中から呼ばれ、ここでモーダルを回すと tick が再入してしまう。
        // 一旦抜けてから確認する(libghostty は complete / deny されるまで state を保持する)
        nonisolated(unsafe) let state = state
        let availableMimes = available
        DispatchQueue.main.async { [weak view] in
            MainActor.assumeIsolated {
                // view や surface が消えていれば close() が要求を断り済み
                guard let view, let surface = view.surface else { return }
                // どのペインが尋ねているかアラートに出ないので、裏のペインの要求に誤って Allow しないよう断る
                guard prompt == .paste || view.focused else {
                    view.clipboardPromptPending = nil
                    logger.info(
                        "denying clipboard request from unfocused pane: \(String(describing: prompt), privacy: .public)"
                    )
                    ghostty_surface_deny_clipboard_request(surface, state)
                    return
                }
                let allowed = ask(prompt, preview: preview)
                // runModal の間も main queue は回り、ペインが閉じて surface が解放されうる。その場合は close() が断り済み
                guard let surface = view.surface else { return }
                view.clipboardPromptPending = nil
                guard allowed else {
                    ghostty_surface_deny_clipboard_request(surface, state)
                    return
                }
                complete(surface, text: text, available: availableMimes, state: state, confirmed: true)
            }
        }
    }

    /// 確認の対象でない要求(LIST、未知の値)は nil。呼び手は拒否する
    static func prompt(for request: ghostty_clipboard_request_e) -> ClipboardPrompt? {
        switch request {
        case GHOSTTY_CLIPBOARD_REQUEST_PASTE: .paste
        case GHOSTTY_CLIPBOARD_REQUEST_OSC_52_READ, GHOSTTY_CLIPBOARD_REQUEST_KITTY_READ: .read
        case GHOSTTY_CLIPBOARD_REQUEST_OSC_52_WRITE, GHOSTTY_CLIPBOARD_REQUEST_KITTY_WRITE: .write
        default: nil
        }
    }

    private static func ask(_ prompt: ClipboardPrompt, preview: String) -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = prompt.message
        alert.informativeText = prompt.explanation
        // プログラムが決めた本文を、hui の説明文と地続きの文章に見せないため別の枠に出す
        let scroll = NSTextView.scrollableTextView()
        scroll.frame = NSRect(x: 0, y: 0, width: 420, height: 160)
        scroll.borderType = .bezelBorder
        if let textView = scroll.documentView as? NSTextView {
            textView.string = preview
            textView.isEditable = false
            // キーフォーカスを取らせず、Escape / Return をボタンに届かせる
            textView.isSelectable = false
            textView.isRichText = false
            textView.font = .monospacedSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        }
        alert.accessoryView = scroll
        alert.addButton(withTitle: prompt.confirmButtonTitle)
        // NSAlert が Escape を自動で割り当てるのは "Cancel" という題のボタンだけ
        alert.addButton(withTitle: prompt.cancelButtonTitle).keyEquivalent = "\u{1b}"
        return alert.runModal() == .alertFirstButtonReturn
    }

    static func write(
        _ userdata: UnsafeMutableRawPointer?,
        location: ghostty_clipboard_e,
        content: UnsafePointer<ghostty_clipboard_content_s>?,
        len: Int,
        confirm: Bool
    ) {
        guard location == GHOSTTY_CLIPBOARD_STANDARD else { return }
        guard let content, len > 0 else { return }

        for i in 0..<len {
            let entry = content[i]
            guard let mime = entry.mime, ClipboardMime.isText(String(cString: mime)) else { continue }
            let string = decode(entry)
            guard confirm else {
                writeString(string)
                return
            }
            guard let userdata else { return }
            let view = Unmanaged<SurfaceView>.fromOpaque(userdata).takeUnretainedValue()
            guard view.clipboardPromptPending == nil else {
                logger.info("dropping clipboard write while another prompt is pending")
                return
            }
            view.clipboardPromptPending = .write
            // confirmRead と同じく tick の中から呼ばれるので、抜けてからモーダルを出す
            DispatchQueue.main.async { [weak view] in
                MainActor.assumeIsolated {
                    guard let view else { return }
                    guard view.focused else {
                        view.clipboardPromptPending = nil
                        logger.info("dropping clipboard write from unfocused pane")
                        return
                    }
                    let summary = ClipboardContentSummary(mime: textMime, byteCount: string.utf8.count, text: string)
                    let allowed = ask(.write, preview: ClipboardPrompt.preview([summary]))
                    view.clipboardPromptPending = nil
                    guard allowed else { return }
                    writeString(string)
                }
            }
            return
        }
    }

    private static func writeString(_ string: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(string, forType: .string)
    }

    private static func decode(_ entry: ghostty_clipboard_content_s) -> String {
        guard let data = entry.data, entry.len > 0 else { return "" }
        let bytes = UnsafeRawBufferPointer(start: UnsafeRawPointer(data), count: entry.len)
        return String(decoding: bytes, as: UTF8.self)
    }

    private static func complete(
        _ surface: ghostty_surface_t,
        text: String?,
        available: [String],
        state: UnsafeMutableRawPointer?,
        confirmed: Bool = false
    ) {
        // C 文字列は withCString の中でしか生きていないので、complete の呼び出しまで全部ネストする
        withCStrings(available) { availablePtrs in
            availablePtrs.withUnsafeBufferPointer { availableBuf in
                textMime.withCString { mimePtr in
                    if let text {
                        text.withCString { dataPtr in
                            let contents = [
                                ghostty_clipboard_content_s(
                                    mime: mimePtr,
                                    data: dataPtr,
                                    len: text.utf8.count)
                            ]
                            contents.withUnsafeBufferPointer { contentsBuf in
                                var completion = ghostty_clipboard_complete_s(
                                    contents: contentsBuf.baseAddress,
                                    contents_len: contentsBuf.count,
                                    available: availableBuf.baseAddress,
                                    available_len: availableBuf.count,
                                    confirmed: confirmed,
                                    remember: false)
                                ghostty_surface_complete_clipboard_request(surface, &completion, state)
                            }
                        }
                    } else {
                        var completion = ghostty_clipboard_complete_s(
                            contents: nil,
                            contents_len: 0,
                            available: availableBuf.baseAddress,
                            available_len: availableBuf.count,
                            confirmed: confirmed,
                            remember: false)
                        ghostty_surface_complete_clipboard_request(surface, &completion, state)
                    }
                }
            }
        }
    }

    private static func withCStrings(
        _ strings: [String],
        _ body: ([UnsafePointer<CChar>?]) -> Void
    ) {
        var duplicated: [UnsafeMutablePointer<CChar>] = []
        defer { for pointer in duplicated { free(pointer) } }
        var pointers: [UnsafePointer<CChar>?] = []
        for string in strings {
            guard let dup = strdup(string) else { continue }
            duplicated.append(dup)
            pointers.append(UnsafePointer(dup))
        }
        body(pointers)
    }
}
