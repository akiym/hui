import Foundation
import HuiServer

#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

public enum PaneHostError: Error {
    case openpt(Int32)
    case spawn(Int32)
    case cwd(String)
}

// PaneHost の read/write/close メソッドがグローバル関数を隠すので、モジュール名付きで呼ぶ
#if canImport(Darwin)
private func sysClose(_ fd: Int32) -> Int32 { Darwin.close(fd) }
private func sysRead(_ fd: Int32, _ buf: UnsafeMutableRawPointer?, _ n: Int) -> Int { Darwin.read(fd, buf, n) }
private func sysWrite(_ fd: Int32, _ buf: UnsafeRawPointer?, _ n: Int) -> Int { Darwin.write(fd, buf, n) }
#else
private func sysClose(_ fd: Int32) -> Int32 { Glibc.close(fd) }
private func sysRead(_ fd: Int32, _ buf: UnsafeMutableRawPointer?, _ n: Int) -> Int { Glibc.read(fd, buf, n) }
private func sysWrite(_ fd: Int32, _ buf: UnsafeRawPointer?, _ n: Int) -> Int { Glibc.write(fd, buf, n) }
#endif

public final class PaneHost {
    public let id: UUID
    public let cwd: String
    public let pid: pid_t
    public let masterFD: Int32
    public let startedAt: ContinuousClock.Instant

    private struct Stub {
        let pid: pid_t
        /// 終了は waitpid ではなくここの `exit` で知る
        let directory: PaneDirectory
        /// stub を動かしているジョブ。閉じるときに外す
        let label: String
        let jobs: PaneJobs
        /// stub が `exit` を書いた。stub は書いた直後に自分で終わる
        var reportedExit = false

        mutating func readExit() -> ExitStatus? {
            guard let status = directory.readExit() else { return nil }
            reportedExit = true
            return status
        }
    }

    /// stub 越しに起こしたときだけ持つ
    private var stub: Stub?

    private var closed = false
    private var exitStatus: ExitStatus?
    private var endedAt: ContinuousClock.Instant?

    typealias Terminal = (cwd: String, master: Int32, slave: Int32, slavePath: String)

    /// helper は huid の実行ファイル。`--exec-in-tty` でシェルに制御端末を持たせてから exec する
    public convenience init(
        id: UUID, cwd: String, command: ShellCommand, cols: UInt16, rows: UInt16, home: String, helper: URL
    ) throws {
        let terminal = try Self.openTerminal(cwd: cwd, home: home, cols: cols, rows: rows)
        defer { _ = sysClose(terminal.slave) }
        try self.init(id: id, command: command, terminal: terminal, helper: helper)
    }

    /// 開いてある端末に直接 spawn する。失敗したら master を閉じる。slave を閉じるのは呼び出し側
    init(id: UUID, command: ShellCommand, terminal: Terminal, helper: URL) throws {
        let argv = Self.helperArguments(
            helperName: helper.lastPathComponent, cwd: terminal.cwd, path: command.path, argv: command.argv)
        do {
            pid = try Self.spawn(
                path: helper.path, argv: argv, env: Self.environment(of: command, cwd: terminal.cwd),
                slave: terminal.slave)
        } catch {
            _ = sysClose(terminal.master)
            throw error
        }
        self.id = id
        self.cwd = terminal.cwd
        masterFD = terminal.master
        startedAt = .now
    }

    /// stub がシェルを起こした後のペイン。pid はシェルの pid
    init(
        id: UUID, cwd: String, masterFD: Int32, pid: pid_t, stubPID: pid_t, directory: PaneDirectory, label: String,
        jobs: PaneJobs
    ) {
        self.id = id
        self.cwd = cwd
        self.masterFD = masterFD
        self.pid = pid
        stub = Stub(pid: stubPID, directory: directory, label: label, jobs: jobs)
        startedAt = .now
    }

    /// cwd が無ければ home、どちらも無ければ失敗。master は CLOEXEC・非ブロッキングで、slave は開いて winsize を設定した状態で返す。
    /// slave を閉じるのは呼び出し側
    static func openTerminal(cwd: String, home: String, cols: UInt16, rows: UInt16) throws -> Terminal {
        let dir: String
        if isDirectory(cwd) {
            dir = cwd
        } else if isDirectory(home) {
            dir = home
        } else {
            throw PaneHostError.cwd(cwd)
        }
        let (master, slavePath) = try openPTY()
        _ = fcntl(master, F_SETFD, FD_CLOEXEC)
        _ = fcntl(master, F_SETFL, fcntl(master, F_GETFL) | O_NONBLOCK)
        // huid は制御端末を持たないセッションリーダーなので、O_NOCTTY を忘れると huid の制御端末になってしまう
        let slave = open(slavePath, O_RDWR | O_NOCTTY | O_CLOEXEC)
        guard slave >= 0 else {
            let err = errno
            _ = sysClose(master)
            throw PaneHostError.openpt(err)
        }
        // XNU は slave を最初に開いたときに winsize を 0 に戻すので、開いた後に設定する
        var ws = winsize(ws_row: rows, ws_col: cols, ws_xpixel: 0, ws_ypixel: 0)
        _ = ioctl(master, UInt(TIOCSWINSZ), &ws)
        return (dir, master, slave, slavePath)
    }

    static func environment(of command: ShellCommand, cwd: String) -> [String: String] {
        var env = command.env
        env["PWD"] = cwd
        return env
    }

    deinit { close() }

    /// argv は argv[0] を含む。空なら path を argv[0] にする
    static func helperArguments(helperName: String, cwd: String, path: String, argv: [String]) -> [String] {
        [helperName, "--exec-in-tty", "--cwd", cwd, "--argv0", argv.first ?? path, "--", path] + argv.dropFirst()
    }

    static func openPTY() throws -> (master: Int32, slavePath: String) {
        #if canImport(Darwin)
        let master = posix_openpt(O_RDWR | O_NOCTTY)
        guard master >= 0 else { throw PaneHostError.openpt(errno) }
        var name = [CChar](repeating: 0, count: 128)
        guard grantpt(master) == 0, unlockpt(master) == 0, ptsname_r(master, &name, name.count) == 0 else {
            let err = errno
            _ = sysClose(master)
            throw PaneHostError.openpt(err)
        }
        return (master, name.withUnsafeBufferPointer { String(cString: $0.baseAddress!) })
        #else
        // Glibc モジュールには posix_openpt/unlockpt/ptsname が出てこないので、glibc と同じく
        // /dev/ptmx を開いて ioctl で解錠・番号取得する(devpts では grantpt は何もしない)
        let master = open("/dev/ptmx", O_RDWR | O_NOCTTY | O_CLOEXEC)
        guard master >= 0 else { throw PaneHostError.openpt(errno) }
        let tiocsptlck: UInt = 0x4004_5431
        let tiocgptn: UInt = 0x8004_5430
        var unlock: Int32 = 0
        var number: UInt32 = 0
        guard ioctl(master, tiocsptlck, &unlock) == 0, ioctl(master, tiocgptn, &number) == 0 else {
            let err = errno
            _ = sysClose(master)
            throw PaneHostError.openpt(err)
        }
        return (master, "/dev/pts/\(number)")
        #endif
    }

    // posix_spawn の子では setsid の後に TIOCSCTTY を呼べず、端末を開いただけで制御端末になるかは
    // 親の状態に左右される(制御端末の無い huid の下では macOS でならない)。
    // そこで fd 0/1 に slave を渡した helper(huid --exec-in-tty)に明示的に取らせてから exec させる
    static func spawn(path: String, argv: [String], env: [String: String], slave: Int32) throws -> pid_t {
        #if canImport(Darwin)
        var actions: posix_spawn_file_actions_t?
        var attr: posix_spawnattr_t?
        #else
        var actions = posix_spawn_file_actions_t()
        var attr = posix_spawnattr_t()
        #endif
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawnattr_init(&attr)
        defer { posix_spawnattr_destroy(&attr) }

        posix_spawn_file_actions_adddup2(&actions, slave, 0)
        posix_spawn_file_actions_adddup2(&actions, slave, 1)
        // helper の stderr は huid のまま(ログ)にして、Swift ランタイムが起動時に出す診断を画面に出さない。
        // slave への付け替えは exec の直前に helper がする
        #if canImport(Darwin)
        posix_spawn_file_actions_addinherit_np(&actions, 2)
        #endif

        // daemon 側で無視・ブロックしているシグナル(SIGPIPE など)をシェルに引き継がない
        var empty = sigset_t()
        sigemptyset(&empty)
        var all = sigset_t()
        sigfillset(&all)
        posix_spawnattr_setsigmask(&attr, &empty)
        posix_spawnattr_setsigdefault(&attr, &all)
        // 0〜2 は file actions で決めるので、それ以外の huid の fd(他ペインの master など)は一切継がせない
        posix_spawnattr_setflags(
            &attr, spawnSetSID | Int16(POSIX_SPAWN_SETSIGMASK) | Int16(POSIX_SPAWN_SETSIGDEF) | spawnCloexecDefault)

        let cArgv = argv.map { strdup($0) } + [nil]
        let cEnv = env.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer {
            for arg in cArgv { free(arg) }
            for entry in cEnv { free(entry) }
        }
        var pid: pid_t = 0
        let rc = posix_spawn(&pid, path, &actions, &attr, cArgv, cEnv)
        guard rc == 0 else { throw PaneHostError.spawn(rc) }
        return pid
    }

    private static func isDirectory(_ path: String) -> Bool {
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDir) && isDir.boolValue
    }

    public func write(_ data: Data) throws {
        try data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            guard let base = raw.baseAddress else { return }
            var offset = 0
            while offset < raw.count {
                let n = sysWrite(masterFD, base + offset, raw.count - offset)
                if n > 0 {
                    offset += n
                    continue
                }
                let err = errno
                if n < 0, err == EINTR { continue }
                if n < 0, err == EAGAIN || err == EWOULDBLOCK {
                    var pfd = pollfd(fd: masterFD, events: Int16(POLLOUT), revents: 0)
                    _ = poll(&pfd, 1, -1)
                    continue
                }
                throw POSIXError(POSIXErrorCode(rawValue: err) ?? .EIO)
            }
        }
    }

    /// 書けたぶんのバイト数を返す。master が詰まっていれば 0
    public func tryWrite(_ data: Data) throws -> Int {
        guard !data.isEmpty else { return 0 }
        return try data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            while true {
                let n = sysWrite(masterFD, raw.baseAddress, raw.count)
                if n >= 0 { return n }
                let err = errno
                if err == EINTR { continue }
                if err == EAGAIN || err == EWOULDBLOCK { return 0 }
                throw POSIXError(POSIXErrorCode(rawValue: err) ?? .EIO)
            }
        }
    }

    public func read(into buffer: inout [UInt8]) -> Int {
        while true {
            let n = buffer.withUnsafeMutableBytes { sysRead(masterFD, $0.baseAddress, $0.count) }
            if n >= 0 { return n }
            switch errno {
            case EINTR: continue
            case EAGAIN, EWOULDBLOCK: return -1
            // Linux は slave 側が全部閉じると master の read が EIO を返す
            default: return 0
            }
        }
    }

    public func resize(cols: UInt16, rows: UInt16) {
        var ws = winsize(ws_row: rows, ws_col: cols, ws_xpixel: 0, ws_ypixel: 0)
        _ = ioctl(masterFD, UInt(TIOCSWINSZ), &ws)
    }

    public var size: (cols: UInt16, rows: UInt16) {
        var ws = winsize()
        guard ioctl(masterFD, UInt(TIOCGWINSZ), &ws) == 0 else { return (0, 0) }
        return (ws.ws_col, ws.ws_row)
    }

    public var foregroundPID: pid_t {
        let pgrp = tcgetpgrp(masterFD)
        return pgrp > 0 ? pgrp : 0
    }

    public func sendHangup() { kill(pid, SIGHUP) }

    public func sendKill() { kill(pid, SIGKILL) }

    public func reap() -> ExitStatus? {
        if let exitStatus { return exitStatus }
        let result: ExitStatus
        if let stubPID = stub?.pid {
            // シェルは stub の子なので huid からは waitpid できない
            if let reported = stub?.readExit() {
                result = reported
            } else {
                guard kill(stubPID, 0) != 0, errno == ESRCH else { return nil }
                // stub が exit を書いてから消えるまでの間に読んだのかもしれない
                if let reported = stub?.readExit() {
                    result = reported
                } else {
                    // 見届ける stub がいなくなったシェルは、この先終わっても知りようがない
                    HuiServer.log(
                        "pane \(id.uuidString): stub \(stubPID) is gone without an exit status; killing shell \(pid)")
                    kill(pid, SIGKILL)
                    result = .signaled(SIGKILL)
                }
            }
        } else {
            var status: Int32 = 0
            let rc = waitpid(pid, &status, WNOHANG)
            guard rc == pid else { return nil }
            result = ExitStatus(waitStatus: status)
        }
        exitStatus = result
        endedAt = .now
        return result
    }

    public var runtimeMilliseconds: UInt64 {
        let elapsed = (endedAt ?? .now) - startedAt
        let (seconds, attoseconds) = elapsed.components
        return UInt64(max(0, seconds)) * 1000 + UInt64(max(0, attoseconds) / 1_000_000_000_000_000)
    }

    public func close() {
        guard !closed else { return }
        closed = true
        if let stub {
            // stub は launchd の子なので、終わった後の pid は別のプロセスに使い回されうる。生きている間だけ stub とみなし、
            // exit を書いた stub は自分で終わるところなので触らない
            let runningStub = !stub.reportedExit && kill(stub.pid, 0) == 0 ? stub.pid : nil
            try? stub.jobs.remove(stub.label, runningStub: runningStub)
            stub.directory.remove()
        }
        _ = sysClose(masterFD)
    }
}
