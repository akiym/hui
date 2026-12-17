import Foundation
import HuiCore

#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

public enum NotifyCommand {
    public static let replyTimeout: Duration = .seconds(2)

    /// 戻り値は huictl の終わり方。-- で包んだときは子の終わり方そのもの
    public static func run(
        _ options: NotifyOptions, environment: [String: String], paths: ServerPaths,
        clientName: String, readStdin: () -> String, stderr: (String) -> Void,
        ttyPath: String = "/dev/tty",
        isForeground: (Int32) -> Bool = { tcgetpgrp($0) == getpgrp() }
    ) async -> ExitStatus {
        var message: String
        if options.messageFromStdin {
            message = NotifyText.trimmingTrailingNewlines(readStdin())
        } else if let given = options.message {
            message = given
        } else if let command = options.command {
            message = NotifyText.message(forCommand: command)
        } else {
            message = options.words.joined(separator: " ")
        }

        var title = options.title ?? NotifyText.defaultTitle
        var childStatus: ExitStatus?
        var failed: Bool?
        if let command = options.command {
            let markedWorking = await markWorking(
                command, paths: paths, clientName: clientName, environment: environment, ttyPath: ttyPath,
                isForeground: isForeground)
            func clearWorking() {
                // 途中で ^Z → bg された後は前景ではないので書かない(tostop なら SIGTTOU で止まり、でなくても前景の別の記録を消す)。
                // 書かなかった working は、持ち主の pgid が前景でなくなっているので huid の既存の掃除で消える
                if markedWorking {
                    sendStatus(
                        ProgramStatusReport(state: "clear", id: nil), ttyPath: ttyPath, isForeground: isForeground)
                }
            }
            do {
                let status = try ChildProcess.run(command)
                clearWorking()
                childStatus = status
                switch status {
                case .exited(0): failed = false
                case .exited, .signaled: failed = true
                }
                if options.title == nil { title = NotifyText.title(forCommand: command, status: status) }
            } catch {
                clearWorking()
                switch error {
                case .notFound(let name):
                    stderr("huictl: \(name): command not found\n")
                    return .exited(127)
                case .cannotExecute(let name, let errno):
                    stderr("huictl: \(name): cannot execute: \(String(cString: strerror(errno)))\n")
                    return .exited(126)
                }
            }
        }

        let pane: UUID?
        switch options.pane {
        case .pane(let id): pane = id
        case .none: pane = nil
        case .environment: pane = PaneEnvironment.pane(in: environment)
        }
        let request = NotifyRequest(
            id: UUID(), pane: pane,
            title: NotifyText.clean(title, maxBytes: NotifyRequest.maxTitleBytes),
            subtitle: options.subtitle.map { NotifyText.clean($0, maxBytes: NotifyRequest.maxSubtitleBytes) },
            body: NotifyText.clean(message, maxBytes: NotifyRequest.maxBodyBytes),
            sound: options.sound, failed: failed)

        let delivered = await deliver(request, paths: paths, clientName: clientName, stderr: stderr)
        if let childStatus { return childStatus }
        return .exited(delivered ? 0 : 1)
    }

    /// 書いたかを返す。条件に欠けるものがあるときと失敗は黙って書かない(stderr にも出さない)
    private static func markWorking(
        _ command: [String], paths: ServerPaths, clientName: String,
        environment: [String: String], ttyPath: String,
        isForeground: (Int32) -> Bool
    ) async -> Bool {
        guard let pane = PaneEnvironment.pane(in: environment), let first = command.first else { return false }
        let name = URL(fileURLWithPath: first).lastPathComponent
        // agent は自分で 7501 を出す。huictl の working の後に agent 自身の idle が同じ app で来ると、完了として通知されてしまう
        guard AgentIdentity.kind(forApp: name) == nil else { return false }
        // 空の書き込みで tty と前景だけを確かめる。huid との往復は、他の条件が揃ったときだけにしたい
        guard StatusCommand.send(Data(), ttyPath: ttyPath, beforeWrite: isForeground) == .written else { return false }
        guard await paneHasNoRecord(pane, paths: paths, clientName: clientName) else { return false }
        let app = ProgramStatusLimits.isValidApp(name) ? name : nil
        return sendStatus(
            ProgramStatusReport(state: "working", id: nil, app: app), ttyPath: ttyPath, isForeground: isForeground)
    }

    /// 本物の記録(huictl status を使うスクリプトなど)や合成の記録を working で上書きして、続く clear で消さないため。
    /// 繋げない・返事が無い・ペインが list に無いときは false
    private static func paneHasNoRecord(_ pane: UUID, paths: ServerPaths, clientName: String) async -> Bool {
        guard
            let client = try? await ServerClient.connect(
                socketPath: paths.socket.path, client: clientName,
                callbackQueue: DispatchQueue(label: "huictl.callback"))
        else { return false }
        defer { client.close() }
        do {
            let panes = try await withThrowingTaskGroup(of: [PaneInfo].self) { group in
                group.addTask { try await client.list() }
                group.addTask {
                    try await Task.sleep(for: replyTimeout)
                    client.close()
                    throw CancellationError()
                }
                defer { group.cancelAll() }
                return try await group.next()!
            }
            guard let info = panes.first(where: { $0.pane == pane }) else { return false }
            return info.status == nil
        } catch {
            return false
        }
    }

    @discardableResult
    private static func sendStatus(
        _ report: ProgramStatusReport, ttyPath: String,
        isForeground: (Int32) -> Bool = { _ in true }
    ) -> Bool {
        guard let sequence = try? ProgramStatusSequence.encode(report) else { return false }
        return StatusCommand.send(sequence, ttyPath: ttyPath, beforeWrite: isForeground) == .written
    }

    private static func deliver(
        _ request: NotifyRequest, paths: ServerPaths, clientName: String,
        stderr: (String) -> Void
    ) async -> Bool {
        let client: ServerClient
        do {
            // huictl には run loop が無いので、既定の .main だとコールバックが走らない
            client = try await ServerClient.connect(
                socketPath: paths.socket.path, client: clientName,
                callbackQueue: DispatchQueue(label: "huictl.callback"))
        } catch {
            stderr("huictl: huid is not running (\(paths.socket.path))\n")
            return false
        }
        defer { client.close() }

        let reply: NotifyReply
        do {
            reply = try await withThrowingTaskGroup(of: NotifyReply.self) { group in
                group.addTask { try await client.notify(request) }
                group.addTask {
                    try await Task.sleep(for: replyTimeout)
                    // notify の待ちは close でしか終わらない
                    client.close()
                    throw CancellationError()
                }
                defer { group.cancelAll() }
                return try await group.next()!
            }
        } catch is CancellationError {
            stderr("huictl: huid did not reply in time\n")
            return false
        } catch {
            stderr("huictl: notify failed: \(error)\n")
            return false
        }
        if let error = reply.error {
            stderr("huictl: \(error)\n")
            return false
        }
        if reply.delivered == 0 {
            stderr("huictl: hui is not connected; the notification was dropped\n")
        }
        return true
    }
}
