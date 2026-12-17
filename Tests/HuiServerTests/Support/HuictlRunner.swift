import Foundation

#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

struct SpawnResult {
    /// シグナルで死んだときは nil
    var code: Int32?
    var signal: Int32?
    var stdout: String
    var stderr: String
}

/// 自分のプロセスグループで起こした子なので、kill(-pid, …) がテストランナーを巻き込まない
final class SpawnedProcess {
    let pid: pid_t
    private let outData = Box<Data>(Data()), errData = Box<Data>(Data())
    private let readers = DispatchGroup()

    // Foundation.Process は Linux で親の SIG_IGN を子に継がせる。ChildProcessTests は走っている間 SIGINT を
    // 無視するので、並行するテストの子が SIGINT で死ななくならないよう INT / TERM を既定に戻して起こす
    init(_ path: String, _ args: [String], env: [String: String], stdin: String? = nil) throws {
        let input = try cloexecPipe()
        let out = try cloexecPipe()
        let err = try cloexecPipe()

        #if canImport(Darwin)
        var attr: posix_spawnattr_t?
        var actions: posix_spawn_file_actions_t?
        #else
        var attr = posix_spawnattr_t()
        var actions = posix_spawn_file_actions_t()
        #endif
        posix_spawnattr_init(&attr)
        defer { posix_spawnattr_destroy(&attr) }
        var defaults = sigset_t()
        sigemptyset(&defaults)
        for signal in [SIGINT, SIGTERM, SIGHUP, SIGPIPE, SIGQUIT] { sigaddset(&defaults, signal) }
        posix_spawnattr_setsigdefault(&attr, &defaults)
        var empty = sigset_t()
        sigemptyset(&empty)
        posix_spawnattr_setsigmask(&attr, &empty)
        posix_spawnattr_setpgroup(&attr, 0)
        posix_spawnattr_setflags(
            &attr, Int16(POSIX_SPAWN_SETSIGDEF) | Int16(POSIX_SPAWN_SETSIGMASK) | Int16(POSIX_SPAWN_SETPGROUP))
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_adddup2(&actions, input.read, 0)
        posix_spawn_file_actions_adddup2(&actions, out.write, 1)
        posix_spawn_file_actions_adddup2(&actions, err.write, 2)

        let cArgv = ([path] + args).map { strdup($0) } + [nil]
        defer { for arg in cArgv { free(arg) } }
        let cEnv = env.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer { for entry in cEnv { free(entry) } }

        var pid: pid_t = 0
        let rc = posix_spawn(&pid, path, &actions, &attr, cArgv, cEnv)
        close(input.read)
        close(out.write)
        close(err.write)
        guard rc == 0 else {
            for fd in [input.write, out.read, err.read] { close(fd) }
            throw POSIXError(POSIXErrorCode(rawValue: rc) ?? .EINVAL)
        }
        self.pid = pid

        // パイプが詰まって子が止まらないよう、読み出しは別スレッドで先に始める。
        // DispatchQueue.global() だと、コアの少ない macOS の runner で finish() の待ちが協調スレッドを埋めたときに
        // 読み出しへスレッドが回らず、待ちが解けなくなった
        for (fd, box) in [(out.read, outData), (err.read, errData)] {
            readers.enter()
            Thread { [readers] in
                box.value = FileHandle(fileDescriptor: fd, closeOnDealloc: true).readDataToEndOfFile()
                readers.leave()
            }.start()
        }
        let writer = FileHandle(fileDescriptor: input.write, closeOnDealloc: true)
        if let stdin { writer.write(Data(stdin.utf8)) }
        try? writer.close()
    }

    func finish() -> SpawnResult {
        var status: Int32 = 0
        while waitpid(pid, &status, 0) < 0 && errno == EINTR {}
        readers.wait()
        let signal = status & 0x7f
        return SpawnResult(
            code: signal == 0 ? (status >> 8) & 0xff : nil, signal: signal == 0 ? nil : signal,
            stdout: String(decoding: outData.value, as: UTF8.self),
            stderr: String(decoding: errData.value, as: UTF8.self))
    }
}

private func cloexecPipe() throws -> (read: Int32, write: Int32) {
    var fds: [Int32] = [0, 0]
    // 並行するテストが起こす長生きの子(huid など)に書き口が漏れると、読み出しが EOF にならない
    guard pipe(&fds) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    for fd in fds { _ = fcntl(fd, F_SETFD, FD_CLOEXEC) }
    return (fds[0], fds[1])
}

func runHuictl(
    _ args: [String], env: [String: String], stdin: String? = nil,
    detachedFromTerminal: Bool = false
) throws -> SpawnResult {
    let huictl = builtExecutable("huictl").path
    // 環境によっては Swift ランタイムが backtrace の保護に失敗して stderr に警告を出し、stderr の検証を汚す
    let env = env.merging(["SWIFT_BACKTRACE": "enable=no"]) { given, _ in given }
    if detachedFromTerminal {
        // -w: setsid(1) は fork し得るので、huictl の終了を待たせて終了コードを受け取る
        return try SpawnedProcess("/usr/bin/setsid", ["-w", huictl] + args, env: env, stdin: stdin).finish()
    }
    return try SpawnedProcess(huictl, args, env: env, stdin: stdin).finish()
}
