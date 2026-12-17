import Foundation
import Testing

@testable import HuiServer

// 打ち込んだ行のエコーには \033 が文字のまま残り、ESC になるのは sh の printf が出したときだけ
private let failingCommand = #"printf '\033]133;C\007'; head -n 1 >/dev/null; printf '\033]133;D;3\007'"# + "\n"

private func listed(_ client: ServerClient, _ pane: UUID) async throws -> PaneInfo {
    try #require(try await client.list().first { $0.pane == pane })
}

/// 指定の名前は前景の名前から取るので、先に前景が process になるのを待つ。
/// huid が C を読むのと前景を見直すのは順が決まっていないので、断られたら送り直す
private func armWhenRunning(
    _ client: ServerClient, _ pane: UUID, _ events: Box<[PaneWatchEvent]>,
    process: String
) async throws {
    try await pollUntil("\(process) in the foreground") { try await listed(client, pane).process == process }
    let deadline = Date().addingTimeInterval(10)
    while true {
        let seen = events.value.count
        try await client.watch(pane, true)
        try await waitUntil("paneWatch for the request") { events.value.dropFirst(seen).contains { $0.pane == pane } }
        let reply = try #require(events.value.dropFirst(seen).first { $0.pane == pane })
        if reply.watching { return }
        guard Date() < deadline else {
            throw WaitTimeout(what: "watch armed (last refusal: \(reply.refusal ?? "none"))")
        }
        try await Task.sleep(for: .milliseconds(50))
    }
}

private func expectFinished(_ events: [NotifyEvent], pane: UUID, title: String, failed: Bool) throws {
    #expect(events.count == 1)
    let event = try #require(events.first)
    #expect(
        event
            == NotifyEvent(
                NotifyRequest(
                    id: event.id, pane: pane, title: title, subtitle: nil, body: "", sound: true, failed: failed)))
}

@Suite(.serialized) struct WatchServerTests {
    @Test func armingAndFinishingReachEveryControlConnection() async throws {
        try await withRelays { relays, client in
            let other = try await connect(relays.paths)
            defer { other.close() }
            let watches = collectWatch(on: client)
            let otherWatches = collectWatch(on: other)
            let notifies = collectNotify(on: client)
            let otherNotifies = collectNotify(on: other)
            let pane = UUID()
            let relay = relays.attach(pane)
            _ = try await relay.waitForAttach()
            relay.type(failingCommand)
            try await armWhenRunning(client, pane, watches, process: "head")
            let armed = PaneWatchEvent(pane: pane, watching: true)
            try await waitUntil("other sees the watch") { otherWatches.value == [armed] }

            relay.type("\n")
            let ended = PaneWatchEvent(pane: pane, watching: false, refusal: nil)
            try await waitUntil("client sees the watch end") { watches.value.last == ended }
            try await waitUntil("other sees the watch end") { otherWatches.value.last == ended }
            // 通知は指定が消えたことより先に流れるので、ここで揃っている
            try expectFinished(notifies.value, pane: pane, title: "head failed (exit 3)", failed: true)
            try expectFinished(otherNotifies.value, pane: pane, title: "head failed (exit 3)", failed: true)
            #expect(notifies.value.first?.id == otherNotifies.value.first?.id)
            #expect(otherWatches.value == [armed, ended])
        }
    }

    @Test func refusalGoesOnlyToTheRequester() async throws {
        try await withRelays { relays, client in
            let other = try await connect(relays.paths)
            defer { other.close() }
            let watches = collectWatch(on: client)
            let otherWatches = collectWatch(on: other)
            let pane = UUID()
            let relay = relays.attach(pane)
            _ = try await relay.waitForAttach()

            try await client.watch(pane, true)
            let notRunning = PaneWatchEvent(pane: pane, watching: false, refusal: "no command is running")
            try await waitUntil("not running refused") { watches.value == [notRunning] }
            let missing = UUID()
            let noPane = PaneWatchEvent(pane: missing, watching: false, refusal: "no such pane")
            try await client.watch(missing, true)
            try await client.watch(missing, false)
            try await waitUntil("no such pane") { watches.value == [notRunning, noPane, noPane] }

            // 断りが other にも流れていれば、この後の指定より先に届いている
            relay.type(failingCommand)
            try await armWhenRunning(client, pane, watches, process: "head")
            try await waitUntil("other sees something") { !otherWatches.value.isEmpty }
            #expect(otherWatches.value.first == PaneWatchEvent(pane: pane, watching: true))
        }
    }

    @Test func listRightAfterWatchIsNotConfusedByPaneWatch() async throws {
        try await withRelays { relays, client in
            let watches = collectWatch(on: client)
            let pane = UUID()
            let relay = relays.attach(pane)
            _ = try await relay.waitForAttach()
            relay.type(failingCommand)
            try await pollUntil("head in the foreground") { try await listed(client, pane).process == "head" }

            try await client.watch(pane, true)
            // paneWatch は list の返事より先に届くので、それを list の待ちに渡すと壊れる
            let info = try await listed(client, pane)
            #expect(info.watching != nil)

            try await armWhenRunning(client, pane, watches, process: "head")
            #expect(try await listed(client, pane).watching == true)
        }
    }

    @Test func cancellingStopsTheNotification() async throws {
        try await withRelays { relays, client in
            let watches = collectWatch(on: client)
            let notifies = collectNotify(on: client)
            let pane = UUID()
            let relay = relays.attach(pane)
            _ = try await relay.waitForAttach()
            relay.type(failingCommand)
            try await armWhenRunning(client, pane, watches, process: "head")
            try await client.watch(pane, false)
            let ended = PaneWatchEvent(pane: pane, watching: false)
            try await waitUntil("watch cancelled") { watches.value.last == ended }
            #expect(try await listed(client, pane).watching == false)

            relay.type("\n")
            // huid は記録してから中継へ流すので、ESC 付きの D が中継に届けば huid は D を読み終えている
            try await relay.waitForOutput("\u{1B}]133;D;3\u{07}")
            // 前景の名前が前の head のまま残っていると、次の head を待たずに指定しにいってしまう
            try await pollUntil("back at the prompt") { try await listed(client, pane).process != "head" }

            relay.type(failingCommand)
            try await armWhenRunning(client, pane, watches, process: "head")
            relay.type("\n")
            try await waitUntil("second command ends") { watches.value.last == ended }
            try expectFinished(notifies.value, pane: pane, title: "head failed (exit 3)", failed: true)
        }
    }

    @Test func resetInTheMiddleKeepsTheWatch() async throws {
        try await withRelays { relays, client in
            let watches = collectWatch(on: client)
            let notifies = collectNotify(on: client)
            let pane = UUID()
            let relay = relays.attach(pane)
            _ = try await relay.waitForAttach()
            relay.type(
                #"printf '\033]133;C\007'; head -n 1 >/dev/null; printf '\033c'; head -n 1 >/dev/null; printf '\033]133;D;0\007'"#
                    + "\n")
            try await armWhenRunning(client, pane, watches, process: "head")

            relay.type("\n")
            // huid は記録してから中継へ流すので、ESC c が中継に届けば huid は RIS を読み終えている
            try await relay.waitForOutput("\u{1B}c")
            #expect(try await listed(client, pane).watching == true)
            #expect(notifies.value.isEmpty)
            #expect(watches.value.last == PaneWatchEvent(pane: pane, watching: true))

            relay.type("\n")
            try await waitUntil("command ends") { watches.value.last == PaneWatchEvent(pane: pane, watching: false) }
            try expectFinished(notifies.value, pane: pane, title: "head finished", failed: false)
        }
    }

    @Test func paneExitWhileWatchingSendsNothing() async throws {
        try await withRelays { relays, client in
            let watches = collectWatch(on: client)
            let notifies = collectNotify(on: client)
            let exited = Box<[PaneExitedEvent]>([])
            client.onPaneExited = { exited.value.append($0) }
            let pane = UUID()
            let relay = relays.attach(pane)
            _ = try await relay.waitForAttach()
            relay.type(#"printf '\033]133;C\007'; head -n 1 >/dev/null; exit 0"# + "\n")
            try await armWhenRunning(client, pane, watches, process: "head")
            let armed = watches.value.count

            relay.type("\n")
            try await waitUntil("pane exits") { exited.value.contains { $0.pane == pane } }
            // 同じ接続の通知は届いた順に呼ばれるので、paneExited より前に流れていればここで見える
            #expect(notifies.value.isEmpty)
            #expect(watches.value.count == armed)
            #expect(try await client.list().isEmpty)
        }
    }

    @Test func syntheticStatusFlowsAsPaneStatusAndList() async throws {
        try await withRelays { relays, client in
            let watches = collectWatch(on: client)
            let statuses = collectStatus(on: client)
            let pane = UUID()
            let relay = relays.attach(pane)
            _ = try await relay.waitForAttach()
            relay.type(failingCommand)
            try await armWhenRunning(client, pane, watches, process: "head")
            try await waitUntil("synthetic working") {
                statuses.value.last?.status?.state == "working" && statuses.value.last?.status?.app == "head"
            }
            let info = try await listed(client, pane)
            #expect(info.status?.state == "working" && info.status?.app == "head")
            #expect((info.status?.since ?? 0) > 0)

            relay.type("\n")
            try await waitUntil("synthetic cleared") { statuses.value.last?.status == nil }
            #expect(try await listed(client, pane).status == nil)

            // 取り消しでも消える
            try await pollUntil("back at the prompt") { try await listed(client, pane).process != "head" }
            relay.type(failingCommand)
            try await armWhenRunning(client, pane, watches, process: "head")
            try await waitUntil("working again") { statuses.value.last?.status?.state == "working" }
            try await client.watch(pane, false)
            try await waitUntil("cancel clears") { statuses.value.last?.status == nil }
            relay.type("\n")
        }
    }

    @Test func syntheticStatusSurvivesAForegroundChange() async throws {
        try await withRelays { relays, client in
            let watches = collectWatch(on: client)
            let pane = UUID()
            let relay = relays.attach(pane)
            _ = try await relay.waitForAttach()
            relay.type(#"printf '\033]133;C\007'; sleep 2; head -n 1 >/dev/null; printf '\033]133;D;0\007'"# + "\n")
            try await armWhenRunning(client, pane, watches, process: "sleep")
            try await pollUntil("head in the foreground") { try await listed(client, pane).process == "head" }
            let info = try await listed(client, pane)
            #expect(info.status?.app == "sleep" && info.status?.state == "working")
            relay.type("\n")
        }
    }

    @Test func watchWithARealRecordKeepsTheRealOne() async throws {
        try await withRelays { relays, client in
            let watches = collectWatch(on: client)
            let statuses = collectStatus(on: client)
            let pane = UUID()
            let relay = relays.attach(pane)
            _ = try await relay.waitForAttach()
            // 本物の記録は前面に居続ける別プロセスグループから出す(シェル自身が出すと、前景が替わったときに古い記録として掃除されうる)。
            // macOS の /bin/sh は bash を起こすので、前景の名前で待てるよう exec で head に替える(pid は同じなので持ち主も変わらない)
            relay.type(
                #"printf '\033]133;C\007'; sh -c 'printf "\033]7501;state=blocked:app=x\033\\\\"; exec head -n 1 >/dev/null'; printf '\033]133;D;0\007'"#
                    + "\n")
            try await pollUntil("real record listed") { try await listed(client, pane).status?.state == "blocked" }
            let seen = statuses.value.count
            try await armWhenRunning(client, pane, watches, process: "head")
            // paneStatus が出るなら paneWatch の直後なので、同じ接続の list の返事までに届いている
            #expect(try await listed(client, pane).status?.state == "blocked")
            #expect(statuses.value.count == seen)
            relay.type("\n")
        }
    }
}
