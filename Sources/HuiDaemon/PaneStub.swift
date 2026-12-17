import Foundation

#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// `huid --pane-stub <dir>`。launchd のジョブとしてペインごとに起き、シェルを起こして終わるまで見届ける。
/// ジョブのプロセスは launchd のセッションにいて制御端末を取れないので、シェルは PaneHost と同じく
/// 新しいセッションの helper(`--exec-in-tty`)に起こさせる
public enum PaneStub {
    public static func run(directory: URL, helper: URL) -> Never {
        // GUI アプリの終了で loginwindow が coalition ごと SIGTERM しても、SIGTERM を無視するシェルならペインが生き残るように。
        // シェルには PaneHost.spawn がシグナルの既定を戻して渡す
        for ignored in [SIGTERM, SIGHUP, SIGINT] { _ = signal(ignored, SIG_IGN) }

        let pane = PaneDirectory(url: directory)
        let spec: PaneSpec
        do {
            // spec が無いのは huid が先に消したということ。huid は直接 spawn に落としているので、何もせず終わる
            guard let taken = try pane.takeSpec() else { exit(0) }
            spec = taken
        } catch {
            pane.writeError("could not read the pane spec: \(error)")
            exit(1)
        }

        let slave = open(spec.tty, O_RDWR | O_NOCTTY | O_CLOEXEC)
        guard slave >= 0 else {
            pane.writeError("could not open \(spec.tty): \(String(cString: strerror(errno)))")
            exit(1)
        }
        let argv = PaneHost.helperArguments(
            helperName: helper.lastPathComponent, cwd: spec.cwd, path: spec.path, argv: spec.argv)
        let shell: pid_t
        do {
            shell = try PaneHost.spawn(path: helper.path, argv: argv, env: spec.env, slave: slave)
        } catch {
            _ = close(slave)
            pane.writeError("could not start \(spec.path): \(error)")
            exit(1)
        }
        // 持ったままだと、シェルが終わっても huid の master が EOF にならない
        _ = close(slave)

        do {
            try pane.writePIDs(shell: shell, stub: getpid())
        } catch {
            // huid は error を見て直接 spawn に落とすので、こちらのシェルは残さない
            kill(shell, SIGKILL)
            _ = wait(for: shell)
            pane.writeError("could not record the shell pid: \(error)")
            exit(1)
        }

        let status = wait(for: shell)
        do {
            try pane.writeExit(rawStatus: status)
        } catch {
            exit(1)
        }
        exit(0)
    }

    private static func wait(for pid: pid_t) -> Int32 {
        var status: Int32 = 0
        while waitpid(pid, &status, 0) < 0, errno == EINTR {}
        return status
    }
}
