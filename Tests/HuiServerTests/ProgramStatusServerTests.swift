import Foundation
import HuiCore
import Testing

@testable import HuiDaemon
@testable import HuiServer

/// シェルが端末へ 7501 の報告を出す printf。body は `state=working:app=x` のような本文
private func printReport(_ body: String) -> String {
    #"printf '\033]7501;\#(body)\033\\'"#
}

/// シェルとは別のプロセスグループで報告を出し、改行を打たれるまで前面に居続ける子。
/// シェルが端末を渡し終える前に報告すると、huid が読んだときの前面がシェルのままに見えるので、少し待ってから報告する。
/// marker を渡すと、報告の後に `<marker>-42` を出す(中継にそれが届けば、huid は報告を処理済み)
private func reportingChild(_ body: String, marker: String? = nil) -> String {
    let mark = marker.map { #" echo \#($0)-$((20+22));"# } ?? ""
    return #"sh -c 'sleep 0.2; printf "\\033]7501;\#(body)\\033\\\\";\#(mark) read line'"#
}

/// ここまでの出力を huid が記録し終えるまで待つ。huid は記録してから中継へ流すので、目印が中継に届けば足りる
private func settle(_ relay: RelayHarness, _ tag: String) async throws {
    relay.type("echo \(tag)-$((20+22))\n")
    try await relay.waitForOutput("\(tag)-42")
}

private func currentMilliseconds() -> Int64 {
    Int64(Date().timeIntervalSince1970 * 1000)
}

private func makePane(_ script: String = "read line", resolveName: @escaping (pid_t) -> String? = ProcessName.of) throws
    -> ServerPane
{
    let command = ShellCommand.make(
        command: ["/bin/sh", "-c", script], integration: .none, env: ["PATH": "/usr/bin:/bin"],
        loginShell: "/bin/sh", home: "/tmp", fileExists: { _ in false })
    let host = try PaneHost(
        id: UUID(), cwd: "/tmp", command: command, cols: 80, rows: 24, home: "/tmp", helper: builtExecutable("huid"))
    return try ServerPane(
        host: host, scrollbackLines: ServerPane.defaultScrollbackLines, helperName: "huid", resolveName: resolveName)
}

/// 入力を読まない子のペイン。canonical モードだと長い入力は捨てられて PTY が塞がらないので、raw にしたのを見届けてから返す
private func makeNonReadingPane() throws -> ServerPane {
    let pane = try makePane("stty raw -echo; echo ready; exec sleep 30")
    var output = Data()
    var buffer = [UInt8](repeating: 0, count: 4096)
    let deadline = Date().addingTimeInterval(5)
    while !String(decoding: output, as: UTF8.self).contains("ready"), Date() < deadline {
        let n = pane.host.read(into: &buffer)
        if n > 0 { output.append(contentsOf: buffer[0..<n]) } else { usleep(10_000) }
    }
    #expect(String(decoding: output, as: UTF8.self).contains("ready"))
    return pane
}

/// 入力の積み残しを、あと room バイトで上限になるところまで溜める。子が読まないので、PTY はやがて受け取らなくなる
private func fillPendingInput(of pane: ServerPane, leavingRoom room: Int) {
    let target = ServerPane.maxPendingInput - room
    // 溜めるたびの flushInput で PTY が少し受け取ることがあるので、ちょうどになるまで足す
    var rounds = 0
    while pane.pendingInput.count < target, rounds < 100 {
        _ = pane.queueInput(Data(repeating: UInt8(ascii: "a"), count: target - pane.pendingInput.count))
        rounds += 1
    }
    #expect(pane.pendingInput.count == target)
}

private let c133 = Data("\u{1B}]133;C\u{07}".utf8)
private let d133 = Data("\u{1B}]133;D;0\u{07}".utf8)

private func osc(_ body: String) -> Data {
    Data("\u{1B}]7501;\(body)\u{1B}\\".utf8)
}

@Suite(.serialized) struct ProgramStatusServerTests {
    // MARK: - 問い合わせへの応答

    @Test func queryIsAnsweredThroughThePTY() async throws {
        try await withRelays { relays, _ in
            let relay = relays.attach(UUID())
            _ = try await relay.waitForAttach()
            // 非カノニカル・echo 無しにして、応答の先頭 8 byte をプログラムに読ませる。ESC は画面に出ないので E に替えて見る
            relay.type(
                #"stty -echo -icanon; printf '\033]7501;?\007'; head -c 8 | tr '\033' 'E'; echo; stty echo icanon"#
                    + "\n")
            try await relay.waitForOutput("E]7501;?")
        }
    }

    @Test func replyIsCompleteAndEndsLikeTheQuery() async throws {
        try await withRelays { relays, _ in
            let relay = relays.attach(UUID())
            _ = try await relay.waitForAttach()
            let bel = Data(
                ("\u{1B}]7501;?:states=idle,working,done,blocked,error:kinds=permission,question,auth\u{07}").utf8)
            let st = Data(
                ("\u{1B}]7501;?:states=idle,working,done,blocked,error:kinds=permission,question,auth\u{1B}\\").utf8)
            func readable(_ reply: Data) -> String {
                String(decoding: reply, as: UTF8.self)
                    .replacingOccurrences(of: "\u{1B}", with: "E")
                    .replacingOccurrences(of: "\u{07}", with: "B")
            }
            relay.type(
                #"stty -echo -icanon; printf '\033]7501;?\007'; head -c \#(bel.count) | tr '\033\007' 'EB'; echo; "#
                    + #"printf '\033]7501;?\033\\'; head -c \#(st.count) | tr '\033\007' 'EB'; echo; stty echo icanon"#
                    + "\n")
            try await relay.waitForOutput(readable(bel))
            try await relay.waitForOutput(readable(st))
        }
    }

    @Test func queryIsAnsweredWhileNoRelayIsAttached() async throws {
        let root = try shortTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let go = root.appendingPathComponent("go").path
        let got = root.appendingPathComponent("got").path
        try await withRelays { relays, _ in
            let relay = relays.attach(UUID())
            _ = try await relay.waitForAttach()
            relay.type(
                #"stty -echo -icanon; while [ ! -e '\#(go)' ]; do sleep 0.1; done; "#
                    + #"printf '\033]7501;?\007'; head -c 8 | tr '\033' 'E' > '\#(got)'; stty echo icanon"# + "\n")
            relay.closeInput()
            #expect(try await relay.waitForExit() == 0)
            // 中継が外れてから問い合わせさせる
            #expect(FileManager.default.createFile(atPath: go, contents: nil))
            try await waitUntil("reply reaches the program") {
                (try? String(contentsOfFile: got, encoding: .utf8)) == "E]7501;?"
            }
        }
    }

    @Test func replayIsNotAnswered() async throws {
        let root = try shortTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let ready = root.appendingPathComponent("ready").path
        let got = root.appendingPathComponent("got").path
        let replyLength = Data(
            ("\u{1B}]7501;?:states=idle,working,done,blocked,error:kinds=permission,question,auth\u{07}").utf8
        ).count
        try await withRelays { relays, _ in
            let pane = UUID()
            let first = relays.attach(pane)
            _ = try await first.waitForAttach()
            // 画面の echo はシェルの行編集で崩れるので頼らない。最初の応答は読み捨て、その後に入力へ届いたものを got へ溜める
            first.type(
                #"stty -echo -icanon; printf '\033]7501;?\007'; head -c \#(replyLength) >/dev/null; printf 'replay-%s\n' mark; : > '\#(ready)'; cat > '\#(got)'"#
                    + "\n")
            try await waitUntil("first reply consumed") { FileManager.default.fileExists(atPath: ready) }
            try await first.waitForOutput("replay-mark")
            first.closeInput()
            #expect(try await first.waitForExit() == 0)

            let second = relays.attach(pane)
            _ = try await second.waitForAttach()
            // 打鍵した行は行編集の横スクロールで頭が画面から外れうるので、プログラムが出した目印で再生の到着を見る。
            // 再生の問い合わせに答えるなら、応答は X より先に入力へ書かれている
            try await second.waitForOutput("replay-mark")
            // 再生は画面の状態から作るので、問い合わせは再生に残らない
            #expect(occurrences(of: Array("\u{1B}]7501;?\u{07}".utf8), in: second.output) == 0)
            second.type("X")
            try await waitUntil("X reaches the program") {
                FileManager.default.contents(atPath: got)?.last == UInt8(ascii: "X")
            }
            #expect(FileManager.default.contents(atPath: got) == Data("X".utf8))
        }
    }

    // MARK: - 報告

    @Test func reportShowsUpInListAndIsPushed() async throws {
        try await withRelays { relays, client in
            let events = collectStatus(on: client)
            let pane = UUID()
            let relay = relays.attach(pane)
            _ = try await relay.waitForAttach()
            relay.type(printReport("state=working:app=claude-code") + "\n")
            try await waitUntil("working pushed") { !events.value.isEmpty }
            let event = try #require(events.value.first)
            #expect(event.pane == pane)
            #expect(event.status?.state == "working")
            #expect(event.status?.app == "claude-code")
            #expect(try await listedStatus(client, pane) == event.status)
            // 出力は書き換えない。libghostty が捨てるので、中継には元のまま流す。
            // 中継へは別の接続で届くので、通知を受けた時点でまだ届いていないことがある
            let raw = Array("\u{1B}]7501;state=working:app=claude-code\u{1B}\\".utf8)
            try await waitUntil("raw sequence reaches the relay") { occurrences(of: raw, in: relay.output) >= 1 }
            #expect(occurrences(of: raw, in: relay.output) == 1)
        }
    }

    @Test func fullReportIsCarriedToListAndPush() async throws {
        try await withRelays { relays, client in
            let events = collectStatus(on: client)
            let pane = UUID()
            let relay = relays.attach(pane)
            _ = try await relay.waitForAttach()
            let before = currentMilliseconds()
            relay.type(
                printReport(
                    "state=blocked:kind=permission:progress=40:app=claude-code:title=44Ot44Kw44Kk44Oz:msg=QWxsb3cgQmFzaD8="
                ) + "\n")
            try await waitUntil("blocked pushed") { !events.value.isEmpty }
            let after = currentMilliseconds()
            let status = try #require(events.value.first?.status)
            #expect(
                status
                    == ProgramStatus(
                        state: "blocked", kind: "permission", progress: 40, app: "claude-code",
                        title: "ログイン", msg: "Allow Bash?", since: status.since))
            // since は Unix 時刻のミリ秒
            #expect((before...after).contains(status.since))
            #expect(try await listedStatus(client, pane) == status)
        }
    }

    @Test func repeatedReportIsNotPushedAgain() async throws {
        try await withRelays { relays, client in
            let events = collectStatus(on: client)
            let relay = relays.attach(UUID())
            _ = try await relay.waitForAttach()
            let working = printReport("state=working:app=claude-code")
            relay.type(working + "\n")
            try await waitUntil("working pushed") { events.value.count == 1 }
            // 2 回目は別の出力として読ませる
            relay.type(working + "\n")
            try await settle(relay, "again")
            relay.type(printReport("state=idle:app=claude-code") + "\n")
            try await waitUntil("idle pushed") { events.value.contains { $0.status?.state == "idle" } }
            // 流れは順に届くので、2 回目の working が流れていたら idle より前に入っている
            #expect(events.value.map { $0.status?.state } == ["working", "idle"])
        }
    }

    @Test func childReportsAndClearAreHandled() async throws {
        try await withRelays { relays, client in
            let events = collectStatus(on: client)
            let pane = UUID()
            let relay = relays.attach(pane)
            _ = try await relay.waitForAttach()

            relay.type(printReport("state=working:app=claude-code:id=sub") + "\n")
            try await settle(relay, "child")
            #expect(try await listedStatus(client, pane) == nil)

            relay.type(printReport("state=working:app=claude-code") + "\n")
            try await waitUntil("working pushed") { events.value.count == 1 }

            // id 付きの clear は子の記録のもの。根の記録は消さない
            relay.type(printReport("state=clear:id=sub") + "\n")
            try await settle(relay, "childclear")
            #expect(try await listedStatus(client, pane)?.state == "working")

            relay.type(printReport("state=clear") + "\n")
            try await waitUntil("clear pushed") { events.value.count == 2 }
            #expect(events.value.map { $0.status?.state } == ["working", nil])
            #expect(try await listedStatus(client, pane) == nil)
        }
    }

    @Test func statusReachesEveryControlConnection() async throws {
        try await withRelays { relays, client in
            let second = try await connect(relays.paths)
            defer { second.close() }
            let firstEvents = collectStatus(on: client)
            let secondEvents = collectStatus(on: second)
            let relay = relays.attach(UUID())
            _ = try await relay.waitForAttach()
            relay.type(printReport("state=working:app=claude-code") + "\n")
            try await waitUntil("both pushed") { !firstEvents.value.isEmpty && !secondEvents.value.isEmpty }
            #expect(firstEvents.value == secondEvents.value)
        }
    }

    // MARK: - 古い記録

    /// 報告した子が前面にいる間は記録が残り、子が終わってシェルがプロンプトを出すと、制御接続から何も問い合わせなくても記録が消えること
    @Test func recordClearsWhenTheShellPrintsItsPromptAfterTheChildExits() async throws {
        try await withRelays { relays, client in
            let events = collectStatus(on: client)
            let pane = UUID()
            let relay = relays.attach(pane)
            let shell = try await relay.waitForAttach().pid
            relay.type(reportingChild("state=working:app=x") + "\n")
            try await waitUntil("working pushed") { !events.value.isEmpty }
            #expect(events.value.first?.status?.app == "x")
            #expect(try await client.foregroundPID(of: pane) != shell)
            #expect(events.value.count == 1)

            // read を終わらせると子が終わり、シェルがプロンプトを出す
            relay.type("\n")
            try await waitUntil("record cleared") { events.value.count == 2 }
            #expect(events.value.last?.status == nil)
            #expect(try await listedStatus(client, pane) == nil)
        }
    }

    /// 前の子が終わると記録は一度消え、同じ内容を報告する次の子の記録は、その子が前面にいる間は残ること
    @Test func aNewJobReportingTheSameBodyGetsItsOwnRecord() async throws {
        try await withRelays { relays, client in
            let events = collectStatus(on: client)
            let pane = UUID()
            let relay = relays.attach(pane)
            let shell = try await relay.waitForAttach().pid
            let body = "state=idle:app=claude-code"

            relay.type(reportingChild(body) + "\n")
            try await waitUntil("idle pushed") { events.value.count == 1 }
            relay.type("\n" + reportingChild(body, marker: "second") + "\n")
            try await relay.waitForOutput("second-42")
            try await waitUntil("dropped then reported again") { events.value.count == 3 }
            #expect(events.value.map { $0.status?.state } == ["idle", nil, "idle"])
            #expect(try await client.foregroundPID(of: pane) != shell)
            #expect(try await listedStatus(client, pane)?.state == "idle")
            #expect(events.value.count == 3)

            relay.type("\n")
            try await waitUntil("second record cleared") { events.value.count == 4 }
            #expect(events.value.last?.status == nil)
        }
    }

    // MARK: - 1 回の出力に重なる報告

    // PTY 越しでは読み取りの区切りを決められないので、ServerPane に出力を直接渡して確かめる
    @Test func reportsInOneReadAreJudgedByTheRecordBeforeAndAfter() throws {
        let pane = try makePane()
        defer { pane.host.close() }
        // 途中の working は流れず、最後の記録が前と違えば 1 回だけ変わったことになる
        #expect(
            pane.record(osc("state=working:app=a") + osc("state=working:app=a") + osc("state=idle:app=a")).statusChanged
        )
        #expect(pane.status?.state == "idle")
    }

    @Test func readThatEndsWhereItStartedIsNotAChange() throws {
        let pane = try makePane()
        defer { pane.host.close() }
        #expect(pane.record(osc("state=working:app=a:msg=YQ==")).statusChanged)
        let before = pane.status
        // 同じ state のまま msg を替えて戻す。since は引き継がれるので、記録は元と同じになる
        #expect(!pane.record(osc("state=working:app=a:msg=Yg==") + osc("state=working:app=a:msg=YQ==")).statusChanged)
        #expect(pane.status == before)
    }

    @Test func reportFollowedByClearInOneReadLeavesNothingToPush() throws {
        let pane = try makePane()
        defer { pane.host.close() }
        #expect(!pane.record(osc("state=working:app=a") + osc("state=clear")).statusChanged)
        #expect(pane.status == nil)
    }

    @Test func reportSplitAcrossReadsIsOneReport() throws {
        let pane = try makePane()
        defer { pane.host.close() }
        let bytes = osc("state=working:app=a")
        #expect(!pane.record(Data(bytes.prefix(12))).statusChanged)
        #expect(pane.record(Data(bytes.dropFirst(12))).statusChanged)
        #expect(pane.status?.state == "working")
    }

    // MARK: - 1 回の出力に重なる問い合わせ

    // 入力の積み残しを見るので、子が読まず PTY が塞がったペインに出力を直接渡す
    @Test func queriesInOneReadAreAnsweredInOrderAsOneBlock() throws {
        let pane = try makeNonReadingPane()
        defer {
            pane.host.sendKill()
            pane.host.close()
        }
        let st = Data("\u{1B}\\".utf8)
        let bel = Data([0x07])
        func reply(_ terminator: Data) -> Data {
            Data("\u{1B}]7501;?:states=idle,working,done,blocked,error:kinds=permission,question,auth".utf8)
                + terminator
        }
        let replies = reply(st) + reply(bel) + reply(st)
        // ちょうど入りきる空きでも、3 つとも入る
        fillPendingInput(of: pane, leavingRoom: replies.count)

        pane.record(osc("?") + Data("text".utf8) + Data("\u{1B}]7501;?\u{07}".utf8) + osc("?"))
        #expect(pane.pendingInput.suffix(replies.count) == replies)
    }

    @Test func repliesThatDoNotFitAreNotQueuedAtAll() throws {
        let pane = try makeNonReadingPane()
        defer {
            pane.host.sendKill()
            pane.host.close()
        }
        let reply = Data(
            ("\u{1B}]7501;?:states=idle,working,done,blocked,error:kinds=permission,question,auth\u{1B}\\").utf8)
        // 1 つ半の空き。1 つ目は入るが、3 つぶんには足りない
        fillPendingInput(of: pane, leavingRoom: reply.count + reply.count / 2)
        let before = pane.pendingInput

        pane.record(osc("?") + osc("?") + osc("?"))
        // 途中で切れた応答を読んだプログラムは、続く入力まで応答の続きとして読んでしまうので、1 バイトも入れない
        #expect(pane.pendingInput == before)

        // 入りきる問い合わせには、そのあとも答える
        pane.record(osc("?"))
        #expect(pane.pendingInput.suffix(reply.count) == reply)
    }

    // MARK: - 完了待ちの合成の記録

    @Test func armingMakesASyntheticWorkingRecordUntilTheCommandEnds() throws {
        let pane = try makePane()
        defer { pane.host.close() }
        _ = pane.refreshProcess()
        _ = pane.record(c133)
        #expect(pane.armWatch() == .armed)
        let synthetic = try #require(pane.reportedStatus)
        #expect(
            synthetic.state == "working" && synthetic.app == pane.processName && synthetic.kind == nil
                && synthetic.msg == nil)
        #expect(pane.status == nil)
        #expect(pane.record(d133).statusChanged)
        #expect(pane.reportedStatus == nil)
    }

    @Test func armingInAnAgentMakesNoSyntheticRecord() throws {
        let pane = try makePane(resolveName: { _ in "codex" })
        defer { pane.host.close() }
        // 前景プロセスグループが決まるまで少しかかる
        for _ in 0..<100 where pane.processName == nil {
            _ = pane.refreshProcess()
            Thread.sleep(forTimeInterval: 0.05)
        }
        #expect(pane.processName == "codex")
        _ = pane.record(c133)
        #expect(pane.armWatch() == .armed)
        #expect(pane.reportedStatus == nil)
    }

    @Test func disarmingDropsTheSyntheticRecord() throws {
        let pane = try makePane()
        defer { pane.host.close() }
        _ = pane.record(c133)
        #expect(pane.armWatch() == .armed)
        #expect(pane.reportedStatus != nil)
        #expect(pane.disarmWatch())
        #expect(pane.reportedStatus == nil)
    }

    @Test func realRecordWinsOverTheSyntheticOne() throws {
        let pane = try makePane()
        defer { pane.host.close() }
        _ = pane.record(c133)
        #expect(pane.armWatch() == .armed)
        #expect(pane.record(osc("state=blocked:app=x")).statusChanged)
        #expect(pane.reportedStatus?.state == "blocked")
        #expect(pane.record(osc("state=clear")).statusChanged)
        #expect(pane.reportedStatus?.state == "working")
    }
}
