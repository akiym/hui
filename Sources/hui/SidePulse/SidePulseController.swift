import AppKit
import HuiCore
import os

private let logger = Logger(category: "sidepulse")

@MainActor
final class SidePulseController {
    let config: SidePulseConfig
    private(set) var volume: URL?
    private(set) var isDenied = false

    private let io: any SidePulseDeviceIO
    private let notifications: NotificationCenter
    private var rollup: AgentState = .unknown
    private var lastWritten: String?
    private var timer: Timer?
    private var observers: [NSObjectProtocol] = []
    private var isShutDown = false

    init?(
        config: SidePulseConfig,
        io: any SidePulseDeviceIO = SidePulseDevice(),
        notifications: NotificationCenter = NSWorkspace.shared.notificationCenter
    ) {
        guard config.enabled else { return nil }
        self.config = config
        self.io = io
        self.notifications = notifications

        for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification] {
            observers.append(
                notifications.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.rediscover() }
                })
        }
        observers.append(
            notifications.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) {
                [weak self] _ in
                MainActor.assumeIsolated { self?.didWake() }
            })
        rediscover()
    }

    isolated deinit {
        timer?.invalidate()
        for observer in observers {
            notifications.removeObserver(observer)
        }
    }

    func sync(_ rollup: AgentState) {
        self.rollup = rollup
        writeIfNeeded()
    }

    func rediscover() {
        guard !isShutDown else { return }
        let found = io.discover(configuredPath: config.path)
        guard found != volume else { return }
        volume = found
        lastWritten = nil
        if let found {
            isDenied = false
            logger.info("SidePulse: device found at \(found.path, privacy: .public)")
            // 書き込みが失敗すると fail が止めるので、writeIfNeeded より先に始める
            startTimer()
            writeIfNeeded()
        } else {
            logger.info("SidePulse: device disappeared")
            stopTimer()
        }
    }

    func didWake() {
        if volume == nil {
            rediscover()
        } else {
            lastWritten = nil
            writeIfNeeded()
        }
    }

    func keepAliveTick() {
        guard let volume else { return }
        do {
            try io.keepAlive(volume)
        } catch {
            fail(error, at: volume)
        }
    }

    func shutdown() {
        guard !isShutDown else { return }
        if let volume {
            try? io.write(SidePulseProgram.text(for: .unknown, brightness: config.brightness), to: volume)
        }
        volume = nil
        stopTimer()
        for observer in observers {
            notifications.removeObserver(observer)
        }
        observers.removeAll()
        isShutDown = true
    }

    private func writeIfNeeded() {
        guard let volume else { return }
        let text = SidePulseProgram.text(for: rollup, brightness: config.brightness)
        guard text != lastWritten else { return }
        do {
            try io.write(text, to: volume)
            lastWritten = text
        } catch {
            fail(error, at: volume)
        }
    }

    private func fail(_ error: SidePulseDeviceError, at failed: URL) {
        volume = nil
        lastWritten = nil
        stopTimer()
        switch error {
        case .denied(let code) where code == EROFS:
            isDenied = true
            logger.error("SidePulse: \(failed.path, privacy: .public) is mounted read-only; hui cannot write LEDS.LED")
        case .denied(let code):
            isDenied = true
            logger.error(
                "SidePulse: access to \(failed.path, privacy: .public) was denied (\(code)). Allow hui under System Settings → Privacy & Security → Files and Folders → Removable Volumes, then reload the configuration"
            )
        case .notFound:
            logger.info("SidePulse: \(failed.path, privacy: .public) is gone")
        case .io(let code):
            logger.info("SidePulse: I/O on \(failed.path, privacy: .public) failed (\(code))")
        }
    }

    private func startTimer() {
        guard timer == nil else { return }
        let timer = Timer(timeInterval: 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.keepAliveTick() }
        }
        timer.tolerance = 10
        // モーダルのあいだも keepalive を打ち続けるため(.default だけだと NSAlert.runModal 中に止まる)
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
    }
}
