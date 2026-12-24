import Foundation
import Testing

@testable import HuiDaemon
@testable import HuiServer

private func request(
    pane: UUID, dir: String = "/src/web", agent: String = "claude", title: String = "Fix", worktree: String? = nil,
    prompt: String = "do it"
) -> SpawnRequest {
    SpawnRequest(
        id: UUID(), pane: pane, dir: dir, agent: agent, title: title, worktree: worktree, prompt: prompt)
}

struct SpawnRequestTests {
    @Test func acceptsWhatSbxwrapSends() {
        #expect(request(pane: UUID()).validationError() == nil)
        #expect(request(pane: UUID(), worktree: "claude/fix_1.2", prompt: "--help\n二行目").validationError() == nil)
    }

    @Test(arguments: [
        ("relative", request(pane: UUID(), dir: "web")),
        ("control in dir", request(pane: UUID(), dir: "/a\nb")),
        ("other agent", request(pane: UUID(), agent: "bash")),
        ("no title", request(pane: UUID(), title: " ")),
        ("two-line title", request(pane: UUID(), title: "a\nb")),
        ("long title", request(pane: UUID(), title: String(repeating: "a", count: 81))),
        ("no prompt", request(pane: UUID(), prompt: "\n ")),
        ("NUL", request(pane: UUID(), prompt: "a\0b")),
        ("long prompt", request(pane: UUID(), prompt: String(repeating: "a", count: 32 * 1024 + 1))),
        ("flag as a branch", request(pane: UUID(), worktree: "--recreate")),
    ])
    func rejects(_ name: String, _ request: SpawnRequest) {
        #expect(request.validationError() != nil, "\(name)")
    }

    // sbxwrap の worktree.CheckBranch のテストと同じ並び
    @Test func branchNames() {
        for name in ["feat-x", "claude/fix_1.2", "a"] { #expect(SpawnRequest.isAcceptableBranch(name), "\(name)") }
        for name in [
            "", "-x", "a/../b", "..", "/a", "a/", "a//b", "a/-b", ".git", "a b", "a\n", "a.lock", "a.lock/b", "a.",
            "日本語", String(repeating: "a", count: 101),
        ] {
            #expect(!SpawnRequest.isAcceptableBranch(name), "\(name)")
        }
    }
}

struct WorkerCommandTests {
    /// 偽の sbxwrap に、受け取った引数と自分の pid を書かせる
    private func run(_ request: SpawnRequest, shell: String) throws -> (args: [String], replacedShell: Bool) {
        let root = try shortTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let out = root.appendingPathComponent("out")
        let fake = root.appendingPathComponent("sbxwrap")
        // 実行ファイルをこのプロセスで書くと、並列のテストが fork した子が書き込み fd を持ったまま exec して ETXTBSY になる
        let script = "#!/bin/sh\nprintf '%s\\0' \"$$\" \"$@\" > '\(out.path)'\n"
        let writer = try SpawnedProcess(
            "/bin/sh", ["-c", #"cat > "$0" && chmod 755 "$0""#, fake.path], env: ["PATH": "/usr/bin:/bin"],
            stdin: script)
        #expect(writer.finish().code == 0)
        let argv = WorkerCommand.argv(for: request, shell: shell)
        // ログインシェルの設定が PATH を作り直すので、~/.bash_profile で足す
        try "PATH='\(root.path)':$PATH\n".write(
            to: root.appendingPathComponent(".bash_profile"), atomically: true, encoding: .utf8)
        let child = try SpawnedProcess(
            argv[0], Array(argv.dropFirst()), env: ["HOME": root.path, "PATH": "/usr/bin:/bin"])
        let result = child.finish()
        #expect(result.code == 0, "\(result.stderr)")
        let words = try Data(contentsOf: out).split(separator: 0, omittingEmptySubsequences: false).dropLast().map {
            String(decoding: $0, as: UTF8.self)
        }
        return (Array(words.dropFirst()), words.first == String(child.pid))
    }

    @Test func promptReachesSbxwrapUntouchedAndNoShellRemains() throws {
        let prompt = "-- $HOME `id` $(id) 'q' \"d\" \\ ; exit\n二行目\n"
        let plain = try run(request(pane: UUID(), prompt: prompt), shell: "/bin/bash")
        #expect(plain.args == ["claude", "--existing", "--", prompt])
        #expect(plain.replacedShell)
        let branch = try run(request(pane: UUID(), worktree: "fix/x", prompt: prompt), shell: "/bin/bash")
        #expect(branch.args == ["claude", "--existing", "--worktree", "fix/x", "--", prompt])
    }

    @Test func shellsThatPassArgumentsDifferently() {
        let fish = WorkerCommand.argv(for: request(pane: UUID()), shell: "/opt/homebrew/bin/fish")
        #expect(fish.prefix(6) == ["/opt/homebrew/bin/fish", "-l", "-i", "-c", "exec sbxwrap $argv", "claude"])
        #expect(WorkerCommand.argv(for: request(pane: UUID()), shell: "/usr/bin/nu").first == "/bin/zsh")
    }
}

/// hui の代わりに頼みを受ける制御接続
private struct Listener {
    let client: ServerClient
    let requests = Box<[SpawnRequest]>([])
    let withdrawn = Box<[UUID]>([])

    init(_ paths: ServerPaths) async throws {
        client = try await connect(paths)
        let requests = requests
        let withdrawn = withdrawn
        client.onSpawn = { requests.value.append($0) }
        client.onSpawnWithdrawn = { withdrawn.value.append($0.id) }
        try await client.listenForSpawns()
        // 名乗りには返事が無い。後の要求の返事が来れば処理は済んでいる
        _ = try await client.list()
    }

    func answer(_ request: SpawnRequest, _ outcome: SpawnAnswer.Outcome) async throws {
        try await client.answerSpawn(SpawnAnswer(id: request.id, outcome: outcome))
        _ = try await client.list()
    }
}

private func answers(on client: ServerClient) -> Box<[SpawnAnswer]> {
    let got = Box<[SpawnAnswer]>([])
    client.onSpawnAnswer = { got.value.append($0) }
    return got
}

@Suite(.serialized) struct SpawnServerTests {
    @Test func requestGoesToHuiAndTheAnswerComesBack() async throws {
        try await withRelays { relays, client in
            let pane = UUID()
            _ = try await relays.attach(pane).waitForAttach()
            let bystander = try await connect(relays.paths)
            defer { bystander.close() }
            let overheard = Box(0)
            bystander.onSpawn = { _ in overheard.value += 1 }
            let hui = try await Listener(relays.paths)
            defer { hui.client.close() }
            let got = answers(on: client)

            let first = request(pane: pane, worktree: "x")
            #expect(try await client.spawn(first).error == nil)
            try await waitUntil("hui is asked") { hui.requests.value == [first] }
            let second = try await client.spawn(request(pane: pane))
            #expect(second.error?.contains("waiting for an answer") == true)

            // 名乗っていない接続は答えられない
            try await bystander.answerSpawn(SpawnAnswer(id: first.id, outcome: .launched(UUID())))
            _ = try await bystander.list()
            #expect(got.value.isEmpty)

            try await hui.answer(first, .denied)
            try await waitUntil("the answer") { got.value == [SpawnAnswer(id: first.id, outcome: .denied)] }
            #expect(overheard.value == 0)
        }
    }

    @Test func refusesWithoutHuiOrFromOutsideAPane() async throws {
        try await withRelays { relays, client in
            let pane = UUID()
            _ = try await relays.attach(pane).waitForAttach()
            #expect(try await client.spawn(request(pane: pane)).error == "hui is not running")
            let hui = try await Listener(relays.paths)
            defer { hui.client.close() }
            #expect(try await client.spawn(request(pane: UUID())).error?.contains("not a hui pane") == true)
            #expect(try await client.spawn(request(pane: pane, agent: "bash")).error?.contains("--agent") == true)
            #expect(hui.requests.value.isEmpty)
        }
    }

    @Test func workersAreCountedUntilTheyExitAndCannotStartOthers() async throws {
        try await withRelays { relays, client in
            let pane = UUID()
            _ = try await relays.attach(pane).waitForAttach()
            let hui = try await Listener(relays.paths)
            defer { hui.client.close() }
            var workers: [UUID] = []
            for _ in 0..<Server.maxWorkersPerPane {
                let next = request(pane: pane)
                #expect(try await client.spawn(next).error == nil)
                let worker = UUID()
                try await hui.answer(next, .launched(worker))
                _ = try await relays.attach(worker).waitForAttach()
                workers.append(worker)
            }
            #expect(try await client.spawn(request(pane: pane)).error?.contains("3 workers") == true)
            #expect(try await client.spawn(request(pane: workers[0])).error?.contains("cannot start other") == true)

            let exits = collectExits(on: client)
            try await client.kill(workers[0])
            try await waitUntil("the worker exits") { exits.value.contains { $0.pane == workers[0] } }
            let next = request(pane: pane)
            #expect(try await client.spawn(next).error == nil)

            // 繋ぐ前に閉じられたワーカーも数から外れる
            let never = UUID()
            try await hui.answer(next, .launched(never))
            #expect(try await client.spawn(request(pane: pane)).error != nil)
            try await client.kill(never)
            #expect(try await client.spawn(request(pane: pane)).error == nil)
        }
    }

    @Test func requestEndsWithEitherSide() async throws {
        try await withRelays { relays, client in
            let pane = UUID()
            _ = try await relays.attach(pane).waitForAttach()
            let hui = try await Listener(relays.paths)
            let requester = try await connect(relays.paths)
            let gone = request(pane: pane)
            #expect(try await requester.spawn(gone).error == nil)
            requester.close()
            try await waitUntil("withdrawn") { hui.withdrawn.value == [gone.id] }

            let got = answers(on: client)
            let next = request(pane: pane)
            #expect(try await client.spawn(next).error == nil)
            hui.client.close()
            try await waitUntil("failed") {
                got.value == [
                    SpawnAnswer(id: next.id, outcome: .failed("hui quit before the request was answered"))
                ]
            }
            #expect(try await client.spawn(request(pane: pane)).error == "hui is not running")
        }
    }

    @Test func closingTheRequestingPaneWithdraws() async throws {
        try await withRelays { relays, client in
            let pane = UUID()
            _ = try await relays.attach(pane).waitForAttach()
            let hui = try await Listener(relays.paths)
            defer { hui.client.close() }
            let got = answers(on: client)
            let asked = request(pane: pane)
            #expect(try await client.spawn(asked).error == nil)
            try await client.kill(pane)
            try await waitUntil("withdrawn") { hui.withdrawn.value == [asked.id] }
            try await waitUntil("failed") {
                got.value == [SpawnAnswer(id: asked.id, outcome: .failed("the requesting pane was closed"))]
            }
        }
    }
}

@Suite(.serialized) struct SpawnCommandTests {
    private let args = ["spawn", "--dir", "/src/web", "--agent", "claude", "--title", "ログイン修正"]

    private func environment(_ paths: ServerPaths, pane: UUID?) -> [String: String] {
        var env = ["HUI_TEST_ROOT": paths.directory.deletingLastPathComponent().path, "PATH": "/usr/bin:/bin"]
        env["HUI_PANE"] = pane?.uuidString
        return env
    }

    @Test func parses() throws {
        let command = try HuictlCommand.parse(args + ["--worktree", "x", "--new-sandbox"])
        #expect(
            command
                == .spawn(
                    SpawnOptions(
                        dir: "/src/web", agent: "claude", title: "ログイン修正", worktree: "x", newSandbox: true)))
        for bad in [["spawn"], args + ["--command", "sh"], args + ["extra"], args + ["--worktree"]] {
            #expect(throws: HuictlUsageError.self) { try HuictlCommand.parse(bad) }
        }
    }

    @Test func exitCodeTellsTheAnswer() async throws {
        try await withRelays { relays, _ in
            let pane = UUID()
            _ = try await relays.attach(pane).waitForAttach()
            let hui = try await Listener(relays.paths)
            defer { hui.client.close() }
            let outcomes: [(SpawnAnswer.Outcome, Int32)] = [(.launched(UUID()), 0), (.denied, 3), (.failed("no"), 1)]
            let index = Box(0)
            let client = hui.client
            let requests = hui.requests
            client.onSpawn = { request in
                requests.value.append(request)
                let outcome = outcomes[index.value].0
                index.value += 1
                Task { try? await client.answerSpawn(SpawnAnswer(id: request.id, outcome: outcome)) }
            }
            for (_, code) in outcomes {
                let result = try runHuictl(args, env: environment(relays.paths, pane: pane), stdin: "一行目\n二行目\n")
                #expect(result.code == code, "\(result.stderr)")
            }
            #expect(requests.value.map(\.prompt) == Array(repeating: "一行目\n二行目\n", count: 3))
            #expect(requests.value.allSatisfy { $0.pane == pane && $0.title == "ログイン修正" })
        }
    }

    @Test func stoppingHuictlWithdraws() async throws {
        try await withRelays { relays, _ in
            let pane = UUID()
            _ = try await relays.attach(pane).waitForAttach()
            let hui = try await Listener(relays.paths)
            defer { hui.client.close() }
            let child = try SpawnedProcess(
                builtExecutable("huictl").path, args, env: environment(relays.paths, pane: pane), stdin: "p")
            try await waitUntil("asked") { hui.requests.value.count == 1 }
            kill(child.pid, SIGKILL)
            _ = child.finish()
            try await waitUntil("withdrawn") { hui.withdrawn.value == hui.requests.value.map(\.id) }
        }
    }

    @Test func failsOutsideAPaneAndWithoutHuid() async throws {
        let root = try shortTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = ServerPaths(directory: root.appendingPathComponent("state"))
        let outside = try runHuictl(args, env: environment(paths, pane: nil), stdin: "p")
        #expect(outside.code == 1 && outside.stderr.contains("HUI_PANE"))
        let alone = try runHuictl(args, env: environment(paths, pane: UUID()), stdin: "p")
        #expect(alone.code == 1 && alone.stderr.contains("huid is not running"))
        let blank = try runHuictl(args, env: environment(paths, pane: UUID()), stdin: "\n")
        #expect(blank.code == 2 && blank.stderr.contains("prompt"))
    }
}
