// Ghostty v1.4.0 macos/Sources/Ghostty/Ghostty.App.swift から移植(MIT)
import AppKit
import GhosttyKit
import HuiCore
import os

private let logger = Logger(category: "ghostty")

enum GhosttyError: Error {
    case initFailed
}

@MainActor
protocol GhosttyAppDelegate: AnyObject {
    func surface(_ paneID: PaneID, didSetTitle: String)
    func surface(_ paneID: PaneID, didSetPwd: String)
    func surfaceDidRequestClose(_ paneID: PaneID)
    /// Ghostty の keybind reload_config(soft でないもの)から。hui の config.toml も含めた再読込を期待する
    func ghosttyDidRequestConfigReload()
}

@MainActor
final class GhosttyApp {
    weak var delegate: GhosttyAppDelegate?
    let app: ghostty_app_t

    // runtime config の userdata は ghostty_app_new より前に渡す必要があり、その時点ではまだ self を使えない。
    // そこで先に作れる箱を userdata にし、init の最後で self を入れる
    @MainActor
    private final class Context {
        weak var owner: GhosttyApp?
    }

    private let context: Context
    // soft な reload_config で今の config を当て直すために保持する
    private var config: ghostty_config_t
    let extraConfigFile: URL?
    private var observers: [NSObjectProtocol] = []

    private(set) var backgroundColor: NSColor
    private(set) var foregroundColor: NSColor
    // herdr の terminal テーマと同じく、フォーカス枠は ANSI 青(palette 4)、非フォーカスの境界は ANSI 白(palette 7)
    private(set) var focusBorderColor: NSColor
    private(set) var dividerColor: NSColor

    private static func loadBackgroundColor(_ config: ghostty_config_t) -> NSColor {
        var color = ghostty_config_color_s()
        let key = "background"
        guard ghostty_config_get(config, &color, key, UInt(key.lengthOfBytes(using: .utf8))) else {
            return .windowBackgroundColor
        }
        return nsColor(color)
    }

    private static func loadForegroundColor(_ config: ghostty_config_t) -> NSColor {
        var color = ghostty_config_color_s()
        let key = "foreground"
        guard ghostty_config_get(config, &color, key, UInt(key.lengthOfBytes(using: .utf8))) else {
            return .textColor
        }
        return nsColor(color)
    }

    private static func loadPaletteColor(_ config: ghostty_config_t, index: Int, fallback: NSColor) -> NSColor {
        var palette = ghostty_config_palette_s()
        let key = "palette"
        guard ghostty_config_get(config, &palette, key, UInt(key.lengthOfBytes(using: .utf8))) else {
            return fallback
        }
        // colors は C の固定長配列で Swift では 256 要素のタプルになるので、ポインタ経由で添字アクセスする
        let color = withUnsafePointer(to: &palette.colors) { tuple in
            tuple.withMemoryRebound(to: ghostty_config_color_s.self, capacity: 256) { $0[index] }
        }
        return nsColor(color)
    }

    private static func nsColor(_ color: ghostty_config_color_s) -> NSColor {
        NSColor(srgbRed: CGFloat(color.r) / 255, green: CGFloat(color.g) / 255, blue: CGFloat(color.b) / 255, alpha: 1)
    }

    init(extraConfigFile: URL? = nil) throws {
        // ghostty_init がリソースディレクトリ(terminfo、shell integration など)を解決する前に設定しておく必要がある
        // swift run では存在しないので、その場合は libghostty 自身の探索に任せる
        if let resourceURL = Bundle.main.resourceURL {
            let path = resourceURL.appendingPathComponent("ghostty").path
            if FileManager.default.fileExists(atPath: path) {
                setenv("GHOSTTY_RESOURCES_DIR", path, 1)
            }
        }

        guard ghostty_init(UInt(CommandLine.argc), CommandLine.unsafeArgv) == GHOSTTY_SUCCESS else {
            logger.critical("ghostty_init failed")
            throw GhosttyError.initFailed
        }

        guard let config = GhosttyConfig.load(extraFile: extraConfigFile) else {
            throw GhosttyError.initFailed
        }

        let context = Context()
        var runtime = GhosttyApp.makeRuntimeConfig(userdata: Unmanaged.passUnretained(context).toOpaque())
        guard let app = ghostty_app_new(&runtime, config) else {
            logger.critical("ghostty_app_new failed")
            ghostty_config_free(config)
            throw GhosttyError.initFailed
        }

        self.context = context
        self.config = config
        self.extraConfigFile = extraConfigFile
        self.backgroundColor = GhosttyApp.loadBackgroundColor(config)
        self.foregroundColor = GhosttyApp.loadForegroundColor(config)
        self.focusBorderColor = GhosttyApp.loadPaletteColor(config, index: 4, fallback: .controlAccentColor)
        self.dividerColor = GhosttyApp.loadPaletteColor(config, index: 7, fallback: .separatorColor)
        self.app = app
        context.owner = self

        ghostty_app_set_focus(app, NSApplication.shared.isActive)

        let center = NotificationCenter.default
        observers.append(
            center.addObserver(
                forName: NSTextInputContext.keyboardSelectionDidChangeNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    ghostty_app_keyboard_changed(self.app)
                }
            })
        observers.append(
            center.addObserver(
                forName: NSApplication.didBecomeActiveNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    ghostty_app_set_focus(self.app, true)
                }
            })
        observers.append(
            center.addObserver(
                forName: NSApplication.didResignActiveNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    ghostty_app_set_focus(self.app, false)
                }
            })
    }

    isolated deinit {
        let center = NotificationCenter.default
        for observer in observers { center.removeObserver(observer) }
        ghostty_app_free(app)
        ghostty_config_free(config)
    }

    /// Ghostty の設定を読み直して全 surface に当て、色も取り直す。読めなければ何もしない(ログのみ)
    func reloadConfig() {
        guard let newConfig = GhosttyConfig.load(extraFile: extraConfigFile) else { return }
        ghostty_app_update_config(app, newConfig)
        // libghostty は update_config の中で自分用の複製を作り終えるので、古い config はこの場で解放してよい
        ghostty_config_free(config)
        config = newConfig
        backgroundColor = GhosttyApp.loadBackgroundColor(newConfig)
        foregroundColor = GhosttyApp.loadForegroundColor(newConfig)
        focusBorderColor = GhosttyApp.loadPaletteColor(newConfig, index: 4, fallback: .controlAccentColor)
        dividerColor = GhosttyApp.loadPaletteColor(newConfig, index: 7, fallback: .separatorColor)
    }

    func tick() {
        ghostty_app_tick(app)
    }

    /// `keepsAfterExit` なら、コマンドが終わっても surface を閉じずに出力を見せ、次のキーで閉じる
    func makeSurface(
        for view: SurfaceView, cwd: String, attachment: (environment: [String: String], command: String)?,
        keepsAfterExit: Bool = false
    ) {
        var cfg = ghostty_surface_config_new()
        cfg.platform_tag = GHOSTTY_PLATFORM_MACOS
        let viewPointer = Unmanaged.passUnretained(view).toOpaque()
        cfg.platform.macos.nsview = viewPointer
        cfg.userdata = viewPointer
        cfg.scale_factor = Double(view.window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2)
        cfg.context = GHOSTTY_SURFACE_CONTEXT_WINDOW
        cfg.wait_after_command = keepsAfterExit

        var pairs: [(key: String, value: String)] = [("HUI", "1")]
        if let attachment {
            pairs += attachment.environment.sorted { $0.key < $1.key }.map { (key: $0.key, value: $0.value) }
        }
        // C 文字列と env_vars 配列は ghostty_surface_new の呼び出し中だけ生きていればよい(libghostty 側で複製される)
        let cStrings: [(key: UnsafeMutablePointer<CChar>, value: UnsafeMutablePointer<CChar>)] = pairs.map {
            (key: strdup($0.key)!, value: strdup($0.value)!)
        }
        defer {
            for pair in cStrings {
                free(pair.key)
                free(pair.value)
            }
        }
        var envVars = cStrings.map { ghostty_env_var_s(key: UnsafePointer($0.key), value: UnsafePointer($0.value)) }
        let command = attachment?.command ?? ""

        let surface: ghostty_surface_t? = cwd.withCString { (cwdPtr) -> ghostty_surface_t? in
            command.withCString { (commandPtr) -> ghostty_surface_t? in
                envVars.withUnsafeMutableBufferPointer {
                    (buf: inout UnsafeMutableBufferPointer<ghostty_env_var_s>) -> ghostty_surface_t? in
                    cfg.working_directory = cwd.isEmpty ? nil : cwdPtr
                    cfg.command = attachment == nil ? nil : commandPtr
                    cfg.env_vars = buf.baseAddress
                    cfg.env_var_count = buf.count
                    return ghostty_surface_new(app, &cfg)
                }
            }
        }

        guard let surface else {
            logger.error("ghostty_surface_new failed")
            return
        }
        view.attach(surface)
    }

    private func handleAction(target: ghostty_target_s, action: ghostty_action_s) -> Bool {
        switch action.tag {
        case GHOSTTY_ACTION_CELL_SIZE, GHOSTTY_ACTION_INITIAL_SIZE, GHOSTTY_ACTION_SIZE_LIMIT, GHOSTTY_ACTION_RENDER:
            return true
        case GHOSTTY_ACTION_OPEN_URL:
            Self.openURL(action.action.open_url)
            return true
        case GHOSTTY_ACTION_RELOAD_CONFIG:
            // soft は現在の config を当て直すだけ。そうでなければ hui の config.toml も含めた再読込を Session に任せる
            if action.action.reload_config.soft {
                ghostty_app_update_config(app, config)
            } else {
                // keybind 経由では ghostty_surface_key の中から呼ばれるので、モーダルや surface 作成をその中で走らせない
                DispatchQueue.main.async { [weak self] in
                    MainActor.assumeIsolated { self?.delegate?.ghosttyDidRequestConfigReload() }
                }
            }
            return true
        default:
            break
        }

        guard target.tag == GHOSTTY_TARGET_SURFACE,
            let surface = target.target.surface,
            let surfaceUserdata = ghostty_surface_userdata(surface)
        else {
            return false
        }
        let view = Unmanaged<SurfaceView>.fromOpaque(surfaceUserdata).takeUnretainedValue()

        switch action.tag {
        case GHOSTTY_ACTION_SET_TITLE:
            guard let cTitle = action.action.set_title.title else { return false }
            let title = String(cString: cTitle)
            view.delegate?.surface(view.paneID, didSetTitle: title)
            return true

        case GHOSTTY_ACTION_PWD:
            guard let cPwd = action.action.pwd.pwd else { return false }
            let pwd = String(cString: cPwd)
            view.delegate?.surface(view.paneID, didSetPwd: pwd)
            return true

        case GHOSTTY_ACTION_MOUSE_SHAPE:
            view.setCursor(for: action.action.mouse_shape)
            return true

        case GHOSTTY_ACTION_SHOW_CHILD_EXITED:
            // 起動直後に落ちるシェルで閉じては開き直すのを繰り返さないよう、ペインは残して出力を見せ、閉じるのは close_pane に任せる
            let exited = action.action.child_exited
            logger.info(
                "child exited: code=\(exited.exit_code, privacy: .public) runtime_ms=\(exited.timetime_ms, privacy: .public)"
            )
            return false

        case GHOSTTY_ACTION_SCROLLBAR:
            let bar = action.action.scrollbar
            view.setScrollbar(total: Int(bar.total), offset: Int(bar.offset), len: Int(bar.len))
            return true

        case GHOSTTY_ACTION_START_SEARCH:
            view.startSearch(needle: action.action.start_search.needle.map { String(cString: $0) } ?? "")
            return true

        case GHOSTTY_ACTION_END_SEARCH:
            view.endSearch()
            return true

        case GHOSTTY_ACTION_SEARCH_TOTAL:
            view.setSearchTotal(Int(action.action.search_total.total))
            return true

        case GHOSTTY_ACTION_SEARCH_SELECTED:
            view.setSearchSelected(Int(action.action.search_selected.selected))
            return true

        case GHOSTTY_ACTION_RENDERER_HEALTH:
            if action.action.renderer_health == GHOSTTY_RENDERER_HEALTH_UNHEALTHY {
                logger.warning("renderer unhealthy")
            } else {
                logger.info("renderer healthy")
            }
            return true

        default:
            return false
        }
    }

    nonisolated private static let untrustedURLSchemes: Set<String> = ["http", "https", "mailto"]

    nonisolated static func urlToOpen(kind: ghostty_action_open_url_kind_e, string: String) -> URL? {
        switch kind {
        case GHOSTTY_ACTION_OPEN_URL_KIND_TEXT, GHOSTTY_ACTION_OPEN_URL_KIND_HTML:
            if let candidate = URL(string: string), candidate.scheme != nil {
                return candidate
            }
            return URL(fileURLWithPath: NSString(string: string).standardizingPath)
        default:
            // OSC 8 と種別不明のリンクは端末出力由来で信用できないので、ローカルファイルや任意アプリのスキームは開かない
            guard let url = URL(string: string),
                let scheme = url.scheme?.lowercased(),
                untrustedURLSchemes.contains(scheme)
            else {
                return nil
            }
            return url
        }
    }

    private static func openURL(_ value: ghostty_action_open_url_s) {
        guard let cURL = value.url else { return }
        let bytes = UnsafeRawBufferPointer(start: UnsafeRawPointer(cURL), count: Int(value.len))
        let string = String(decoding: bytes, as: UTF8.self)

        guard let url = urlToOpen(kind: value.kind, string: string) else {
            logger.info("refused to open untrusted URL")
            return
        }
        _ = NSWorkspace.shared.open(url)
    }

    // MARK: - Runtime callbacks

    // C の関数ポインタに変換するクロージャはアクター分離を持てないので、nonisolated な文脈で組み立てる
    nonisolated private static func makeRuntimeConfig(userdata: UnsafeMutableRawPointer) -> ghostty_runtime_config_s {
        ghostty_runtime_config_s(
            userdata: userdata,
            supports_selection_clipboard: false,
            wakeup_cb: { userdata in GhosttyApp.wakeup(userdata) },
            action_cb: { app, target, action in GhosttyApp.action(app, target: target, action: action) },
            read_clipboard_cb: { userdata, location, state, mimes, mimesLen, list in
                GhosttyApp.readClipboard(
                    userdata,
                    location: location,
                    state: state,
                    mimes: mimes,
                    mimesLen: mimesLen,
                    list: list)
            },
            confirm_read_clipboard_cb: { userdata, confirm, state, request in
                GhosttyApp.confirmReadClipboard(userdata, confirm: confirm, state: state, request: request)
            },
            write_clipboard_cb: { userdata, location, content, len, confirm in
                GhosttyApp.writeClipboard(userdata, location: location, content: content, len: len, confirm: confirm)
            },
            close_surface_cb: { userdata, processAlive in
                GhosttyApp.closeSurface(userdata, processAlive: processAlive)
            }
        )
    }

    // wakeup だけは任意のスレッドから呼ばれるので、メインスレッドに移してから tick する
    nonisolated private static func wakeup(_ userdata: UnsafeMutableRawPointer?) {
        guard let userdata else { return }
        let context = Unmanaged<Context>.fromOpaque(userdata).takeUnretainedValue()
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                context.owner?.tick()
            }
        }
    }

    // 以下のコールバックは embedded runtime では app の tick(メインスレッド)の中から呼ばれる。
    // Ghostty.app も同じ前提で UI を直接触っている
    nonisolated private static func action(
        _ app: ghostty_app_t?,
        target: ghostty_target_s,
        action: ghostty_action_s
    ) -> Bool {
        guard let app, let appUserdata = ghostty_app_userdata(app) else { return false }
        nonisolated(unsafe) let appUserdataPtr = appUserdata
        let target = target
        let action = action
        return MainActor.assumeIsolated {
            let context = Unmanaged<Context>.fromOpaque(appUserdataPtr).takeUnretainedValue()
            return context.owner?.handleAction(target: target, action: action) ?? false
        }
    }

    nonisolated private static func readClipboard(
        _ userdata: UnsafeMutableRawPointer?,
        location: ghostty_clipboard_e,
        state: UnsafeMutableRawPointer?,
        mimes: UnsafePointer<UnsafePointer<CChar>?>?,
        mimesLen: Int,
        list: Bool
    ) -> ghostty_clipboard_read_result_e {
        nonisolated(unsafe) let userdata = userdata
        let location = location
        nonisolated(unsafe) let state = state
        nonisolated(unsafe) let mimes = mimes
        let raw = MainActor.assumeIsolated {
            Clipboard.read(
                userdata,
                location: location,
                state: state,
                mimes: mimes,
                mimesLen: mimesLen,
                list: list
            ).rawValue
        }
        return ghostty_clipboard_read_result_e(rawValue: raw)
    }

    nonisolated private static func confirmReadClipboard(
        _ userdata: UnsafeMutableRawPointer?,
        confirm: UnsafePointer<ghostty_clipboard_confirm_s>?,
        state: UnsafeMutableRawPointer?,
        request: ghostty_clipboard_request_e
    ) {
        nonisolated(unsafe) let userdata = userdata
        nonisolated(unsafe) let confirm = confirm
        nonisolated(unsafe) let state = state
        let request = request
        MainActor.assumeIsolated {
            Clipboard.confirmRead(userdata, confirm: confirm, state: state, request: request)
        }
    }

    nonisolated private static func writeClipboard(
        _ userdata: UnsafeMutableRawPointer?,
        location: ghostty_clipboard_e,
        content: UnsafePointer<ghostty_clipboard_content_s>?,
        len: Int,
        confirm: Bool
    ) {
        nonisolated(unsafe) let userdata = userdata
        let location = location
        nonisolated(unsafe) let content = content
        MainActor.assumeIsolated {
            Clipboard.write(userdata, location: location, content: content, len: len, confirm: confirm)
        }
    }

    /// userdata は app ではなく surface の userdata(SurfaceView)。プロセスが生きていても確認せずに閉じる
    nonisolated private static func closeSurface(_ userdata: UnsafeMutableRawPointer?, processAlive: Bool) {
        guard let userdata else { return }
        nonisolated(unsafe) let surfaceUserdata = userdata
        MainActor.assumeIsolated {
            let view = Unmanaged<SurfaceView>.fromOpaque(surfaceUserdata).takeUnretainedValue()
            view.delegate?.surfaceDidRequestClose(view.paneID)
        }
    }
}
