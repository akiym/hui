import Foundation

#if canImport(Darwin)
import Darwin
import MachO
#else
import Glibc
#endif

/// `huid --exec-in-tty --cwd <dir> --argv0 <name> -- <executable> [args…]`。
/// PaneHost が POSIX_SPAWN_SETSID 付きで、fd 0/1 に PTY の slave を渡して起こす(fd 2 は huid のログ)。
/// posix_spawn の子では TIOCSCTTY を呼べないので、Ghostty が fork の子で setsid + TIOCSCTTY するのと
/// 同じことをここでしてから本来のコマンドに exec する
func execInTTY(_ arguments: ArraySlice<String>) -> Never {
    var arguments = arguments
    var cwd = "/"
    var argv0: String?
    while let argument = arguments.popFirst(), argument != "--" {
        switch argument {
        case "--cwd":
            guard let value = arguments.popFirst() else { execFailure("--cwd needs a directory") }
            cwd = value
        case "--argv0":
            guard let value = arguments.popFirst() else { execFailure("--argv0 needs a name") }
            argv0 = value
        default:
            execFailure("unknown argument to --exec-in-tty: \(argument)")
        }
    }
    guard let executable = arguments.popFirst() else { execFailure("--exec-in-tty needs a command") }

    if ioctl(0, UInt(TIOCSCTTY), CInt(0)) != 0 {
        let err = errno
        // 実装によっては、既に制御端末になっていると失敗を返す。/dev/tty が開ければ持てている
        let tty = open("/dev/tty", O_RDWR | O_NOCTTY)
        guard tty >= 0 else {
            execFailure("could not acquire a controlling terminal: \(String(cString: strerror(err)))")
        }
        close(tty)
    }
    if chdir(cwd) != 0 { _ = chdir("/") }
    guard dup2(0, 2) == 2 else { execFailure("could not set up stderr: \(String(cString: strerror(errno)))") }

    let argv = [argv0 ?? executable] + arguments
    let cArgv = argv.map { strdup($0) } + [nil]
    execv(executable, cArgv)
    execFailure("could not start \(executable): \(String(cString: strerror(errno)))")
}

/// fd 1 はペインの画面なので、理由はそこに見せる
private func execFailure(_ message: String) -> Never {
    let bytes = Array("huid: \(message)\r\n".utf8)
    _ = bytes.withUnsafeBytes { write(1, $0.baseAddress, $0.count) }
    _exit(127)
}

/// argv[0] は "huid" でしかなく、Bundle.main は素のビルドでは実行ファイルの場所を指さないので、カーネルに聞く
func currentExecutable() -> URL? {
    #if canImport(Darwin)
    var size: UInt32 = 0
    _ = _NSGetExecutablePath(nil, &size)
    var buffer = [CChar](repeating: 0, count: Int(size) + 1)
    guard _NSGetExecutablePath(&buffer, &size) == 0 else { return nil }
    let path = buffer.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
    #else
    guard let path = try? FileManager.default.destinationOfSymbolicLink(atPath: "/proc/self/exe") else { return nil }
    #endif
    return URL(fileURLWithPath: path).resolvingSymlinksInPath()
}
