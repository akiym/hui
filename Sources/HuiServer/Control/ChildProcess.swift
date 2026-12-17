import Foundation

#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

public enum ChildProcessError: Error, Equatable {
    case notFound(String)
    case cannotExecute(String, Int32)
}

public enum ChildProcess {
    /// stdin/stdout/stderr と制御端末を継承して argv を PATH から起こし、終わるまで待つ。
    /// 待っているあいだ自分は SIGINT / SIGTERM を無視し(子には既定の処理を渡す)、終わったら戻す
    public static func run(_ argv: [String]) throws(ChildProcessError) -> ExitStatus {
        guard let command = argv.first else { throw .notFound("") }

        #if canImport(Darwin)
        var attr: posix_spawnattr_t?
        #else
        var attr = posix_spawnattr_t()
        #endif
        posix_spawnattr_init(&attr)
        defer { posix_spawnattr_destroy(&attr) }
        var oldInt = sigaction()
        var oldTerm = sigaction()
        sigaction(SIGINT, nil, &oldInt)
        sigaction(SIGTERM, nil, &oldTerm)
        // SIG_IGN とシグナルマスクは exec をまたいで継がれるので、待つ間だけ無視したものは子では既定に戻す。
        // 呼び出し元がもともと無視していたもの(nohup、trap '' INT、非対話シェルの cmd &)は直接起こしたときと同じく継がせる
        var defaults = sigset_t()
        sigemptyset(&defaults)
        if !isIgnored(oldInt) { sigaddset(&defaults, SIGINT) }
        if !isIgnored(oldTerm) { sigaddset(&defaults, SIGTERM) }
        posix_spawnattr_setsigdefault(&attr, &defaults)
        var empty = sigset_t()
        sigemptyset(&empty)
        posix_spawnattr_setsigmask(&attr, &empty)
        posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_SETSIGDEF) | Int16(POSIX_SPAWN_SETSIGMASK))

        let cArgv = argv.map { strdup($0) } + [nil]
        defer { for arg in cArgv { free(arg) } }

        // spawn より前に無視しておく。後だと、子の起動直後の SIGINT で親が死ぬ隙間ができる
        var ignore = sigaction()
        ignore.sa_flags = 0
        sigemptyset(&ignore.sa_mask)
        #if canImport(Darwin)
        ignore.__sigaction_u.__sa_handler = SIG_IGN
        #else
        ignore.__sigaction_handler.sa_handler = SIG_IGN
        #endif
        sigaction(SIGINT, &ignore, nil)
        sigaction(SIGTERM, &ignore, nil)
        defer {
            sigaction(SIGINT, &oldInt, nil)
            sigaction(SIGTERM, &oldTerm, nil)
        }

        var pid: pid_t = 0
        let rc = posix_spawnp(&pid, command, nil, &attr, cArgv, environ)
        guard rc == 0 else {
            throw rc == ENOENT ? .notFound(command) : .cannotExecute(command, rc)
        }

        var status: Int32 = 0
        while waitpid(pid, &status, 0) < 0 {
            if errno != EINTR { return .exited(1) }
        }
        return ExitStatus(waitStatus: status)
    }

    /// 子と同じ終わり方で huictl も終わる。シェルから見た $? は子を直接起こしたときと同じになる
    public static func exit(with status: ExitStatus) -> Never {
        if let signal = signalToReraise(for: status) {
            // bash はスクリプトやループを ^C で止めるかを、前面の子が SIGINT で死んだかで決める。
            // 128 + N で正常終了すると、huictl で包んだコマンドの後ろが走り続けてしまう
            var byDefault = sigaction()
            byDefault.sa_flags = 0
            sigemptyset(&byDefault.sa_mask)
            #if canImport(Darwin)
            byDefault.__sigaction_u.__sa_handler = SIG_DFL
            #else
            byDefault.__sigaction_handler.sa_handler = SIG_DFL
            #endif
            sigaction(signal, &byDefault, nil)
            var unblock = sigset_t()
            sigemptyset(&unblock)
            sigaddset(&unblock, signal)
            pthread_sigmask(SIG_UNBLOCK, &unblock, nil)
            // kill(getpid(), …) だと別スレッドに配られて、終わる前に下の exit が走り得る
            raise(signal)
        }
        #if canImport(Darwin)
        Darwin.exit(status.relayExitCode)
        #else
        Glibc.exit(status.relayExitCode)
        #endif
    }

    /// 自分に送り直すシグナル。コアを吐くものや捕まえられないものは送り直さず、128 + N で終わる
    public static func signalToReraise(for status: ExitStatus) -> Int32? {
        guard case .signaled(let signal) = status, [SIGINT, SIGTERM, SIGHUP, SIGPIPE].contains(signal) else {
            return nil
        }
        return signal
    }

    private static func isIgnored(_ action: sigaction) -> Bool {
        #if canImport(Darwin)
        let handler = action.__sigaction_u.__sa_handler
        #else
        let handler = action.__sigaction_handler.sa_handler
        #endif
        return unsafeBitCast(handler, to: Int.self) == unsafeBitCast(SIG_IGN, to: Int.self)
    }
}
