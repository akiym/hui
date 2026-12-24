import Foundation

public enum SpawnCommand {
    /// 人が断ったときの終了コード。sbxwrap が失敗と区別するのに使う
    public static let deniedStatus: Int32 = 3
    public static let replyTimeout: Duration = .seconds(2)

    private enum Event {
        case answer(SpawnAnswer.Outcome)
        case disconnected
    }

    /// 人が答えるまで待つ。途中で止められると huid との接続が切れ、huid が頼みを取り下げる
    public static func run(
        _ options: SpawnOptions, environment: [String: String], paths: ServerPaths, clientName: String,
        readStdin: () -> String, stderr: (String) -> Void
    ) async -> Int32 {
        guard let pane = PaneEnvironment.pane(in: environment) else {
            stderr("huictl: spawn must run in a hui pane (HUI_PANE is not set)\n")
            return 1
        }
        let request = SpawnRequest(
            id: UUID(), pane: pane, dir: options.dir, agent: options.agent, title: options.title,
            worktree: options.worktree, newSandbox: options.newSandbox, prompt: readStdin())
        if let error = request.validationError() {
            stderr("huictl: \(error)\n")
            return 2
        }

        let client: ServerClient
        do {
            // huictl には run loop が無いので、既定の .main だとコールバックが走らない
            client = try await ServerClient.connect(
                socketPath: paths.socket.path, client: clientName,
                callbackQueue: DispatchQueue(label: "huictl.callback"))
        } catch {
            stderr("huictl: huid is not running (\(paths.socket.path))\n")
            return 1
        }
        defer { client.close() }

        // 答えは受け付けの返事のすぐ後に来うるので、頼む前に受け口を作る
        let (events, feed) = AsyncStream.makeStream(of: Event.self)
        client.onSpawnAnswer = { answer in
            if answer.id == request.id { feed.yield(.answer(answer.outcome)) }
        }
        client.onDisconnect = { feed.yield(.disconnected) }

        do {
            let timeout = Task {
                try await Task.sleep(for: replyTimeout)
                // 返事の待ちは close でしか終わらない
                client.close()
            }
            defer { timeout.cancel() }
            let reply = try await client.spawn(request)
            if let error = reply.error {
                stderr("huictl: \(error)\n")
                return 1
            }
        } catch {
            // spawn を知らない古い huid は、頼みを読み飛ばして何も返さない
            stderr(
                "huictl: huid did not reply; it may be older than this huictl (restart it with Quit and Kill Sessions)\n"
            )
            return 1
        }

        for await event in events {
            switch event {
            case .answer(.launched): return 0
            case .answer(.denied):
                stderr("huictl: the request was denied\n")
                return deniedStatus
            case .answer(.failed(let reason)):
                stderr("huictl: \(reason)\n")
                return 1
            case .disconnected:
                stderr("huictl: huid went away before the request was answered\n")
                return 1
            }
        }
        return 1
    }
}
