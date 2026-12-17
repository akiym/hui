import Foundation
import Testing

@testable import HuiServer

@Test func notifyReachesOtherControlConnectionsOnly() async throws {
    try await withTestServer { paths, _, _ in
        let sender = try await connect(paths)
        let hui = try await connect(paths)
        defer {
            sender.close()
            hui.close()
        }
        let senderGot = Box<[NotifyEvent]>([])
        sender.onNotify = { senderGot.value.append($0) }
        let huiGot = Box<[NotifyEvent]>([])
        hui.onNotify = { huiGot.value.append($0) }
        let request = NotifyRequest(id: UUID(), pane: nil, title: "Done", subtitle: nil, body: "hi", sound: false)
        let reply = try await sender.notify(request)
        #expect(reply == NotifyReply(delivered: 1, error: nil))
        try await waitUntil("hui receives notifyEvent") { huiGot.value == [NotifyEvent(request)] }
        #expect(senderGot.value.isEmpty)
    }
}

@Test func notifyWithoutOtherClientsReportsZero() async throws {
    try await withTestServer { paths, _, _ in
        let sender = try await connect(paths)
        defer { sender.close() }
        let reply = try await sender.notify(
            NotifyRequest(id: UUID(), pane: nil, title: "Done", subtitle: nil, body: "", sound: false))
        #expect(reply.delivered == 0 && reply.error == nil)
    }
}

@Test func oversizedNotifyIsRejectedAndNotForwarded() async throws {
    try await withTestServer { paths, _, _ in
        let sender = try await connect(paths)
        let hui = try await connect(paths)
        defer {
            sender.close()
            hui.close()
        }
        let huiGot = Box<[NotifyEvent]>([])
        hui.onNotify = { huiGot.value.append($0) }
        let reply = try await sender.notify(
            NotifyRequest(
                id: UUID(), pane: nil, title: String(repeating: "a", count: 300), subtitle: nil, body: "", sound: false)
        )
        #expect(reply == NotifyReply(delivered: 0, error: "title exceeds 256 bytes"))
        // 流れていないことは、次の正常な通知が先に届くことで確かめる
        let ok = NotifyRequest(id: UUID(), pane: nil, title: "ok", subtitle: nil, body: "", sound: false)
        _ = try await sender.notify(ok)
        try await waitUntil("hui receives only the valid event") { huiGot.value == [NotifyEvent(ok)] }
    }
}
