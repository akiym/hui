import Foundation
import Testing

@testable import HuiServer

@Test func jsonFramesRoundTrip() throws {
    let request = AttachRequest(
        pane: UUID(), cwd: "/tmp/a b", env: ["TERM": "xterm-ghostty"], command: ["/bin/bash", "--norc"],
        shellIntegration: .none, cols: 80, rows: 24)
    let frame = try Frame(.attach, json: request)
    #expect(frame.kind == .attach)
    #expect(try frame.decode(AttachRequest.self) == request)
    let exited = PaneExitedEvent(pane: request.pane, status: .signaled(9), runtimeMilliseconds: 1200)
    #expect(try Frame(.paneExited, json: exited).decode(PaneExitedEvent.self) == exited)
}

@Test func exitStatusMapsToRelayExitCode() {
    #expect(ExitStatus.exited(3).relayExitCode == 3)
    #expect(ExitStatus.signaled(2).relayExitCode == 130)
}

@Test func exitStatusRoundTrips() throws {
    for status in [ExitStatus.exited(0), .exited(255), .signaled(15)] {
        let message = ExitedMessage(status: status, runtimeMilliseconds: 5)
        #expect(try Frame(.exited, json: message).decode(ExitedMessage.self) == message)
    }
}

@Test func paneInfoStatusIsOptionalOnTheWire() throws {
    let old = #"{"pane":"6F9619FF-8B86-D011-B42D-00C04FC964FF","cwd":"/a","pid":7}"#
    #expect(try JSONDecoder().decode(PaneInfo.self, from: Data(old.utf8)).status == nil)
    let info = PaneInfo(pane: UUID(), cwd: "/a", pid: 7, status: ProgramStatus(state: "idle", since: 5))
    #expect(try JSONDecoder().decode(PaneInfo.self, from: JSONEncoder().encode(info)) == info)
}

@Test func paneStatusFrameRoundTrips() throws {
    let event = PaneStatusEvent(pane: UUID(), status: nil)
    let frame = try Frame(.paneStatus, json: event)
    #expect(frame.type == 10)
    #expect(try frame.decode(PaneStatusEvent.self) == event)
}

@Test func helloFrameIsStableAcrossVersions() throws {
    // hello の JSON キーは版をまたいで固定
    let data = try Frame(.hello, json: HelloRequest(protocolVersion: 1, client: "hui 0.1.0")).payload
    let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    #expect(Set(object.keys) == ["protocolVersion", "client"])
    #expect(ProtocolVersion.current == 2)
}

@Test func notifyFramesRoundTrip() throws {
    let request = NotifyRequest(
        id: UUID(), pane: UUID(), title: "make finished", subtitle: nil, body: "make test", sound: true)
    let frame = try Frame(.notify, json: request)
    #expect(frame.type == 11)
    #expect(try frame.decode(NotifyRequest.self) == request)
    let event = NotifyEvent(request)
    #expect(try Frame(.notifyEvent, json: event).type == 13)
    #expect(try Frame(.notifyEvent, json: event).decode(NotifyEvent.self) == event)
    #expect(event.pane == request.pane && event.title == request.title && event.sound)
    #expect(event.failed == nil)
    var failedRequest = request
    failedRequest.failed = true
    let failedEvent = NotifyEvent(failedRequest)
    #expect(failedEvent.failed == true)
    #expect(try Frame(.notifyEvent, json: failedEvent).decode(NotifyEvent.self).failed == true)
    let legacy = Data(#"{"id":"\#(UUID().uuidString)","title":"t","body":"","sound":true}"#.utf8)
    #expect(try JSONDecoder().decode(NotifyEvent.self, from: legacy).failed == nil)
    let reply = NotifyReply(delivered: 1, error: nil)
    #expect(try Frame(.notifyReply, json: reply).type == 12)
    #expect(try Frame(.notifyReply, json: reply).decode(NotifyReply.self) == reply)
}

@Test func notifyRequestValidatesLimits() {
    func request(title: String = "t", subtitle: String? = nil, body: String = "") -> NotifyRequest {
        NotifyRequest(id: UUID(), pane: nil, title: title, subtitle: subtitle, body: body, sound: false)
    }
    #expect(request().validationError() == nil)
    #expect(request(title: String(repeating: "a", count: 256)).validationError() == nil)
    #expect(request(title: String(repeating: "a", count: 257)).validationError() == "title exceeds 256 bytes")
    #expect(request(subtitle: String(repeating: "あ", count: 86)).validationError() == "subtitle exceeds 256 bytes")
    #expect(request(body: String(repeating: "b", count: 2049)).validationError() == "body exceeds 2048 bytes")
}

@Test func paneInfoProcessIsOptionalOnTheWire() throws {
    let old = #"{"pane":"6F9619FF-8B86-D011-B42D-00C04FC964FF","cwd":"/a","pid":7}"#
    #expect(try JSONDecoder().decode(PaneInfo.self, from: Data(old.utf8)).process == nil)
    let info = PaneInfo(pane: UUID(), cwd: "/a", pid: 7, process: "zsh")
    #expect(try JSONDecoder().decode(PaneInfo.self, from: JSONEncoder().encode(info)) == info)
}

@Test func paneProcessFrameRoundTrips() throws {
    let event = PaneProcessEvent(pane: UUID(), process: "vim")
    let frame = try Frame(.paneProcess, json: event)
    #expect(frame.type == 15)
    #expect(try frame.decode(PaneProcessEvent.self) == event)
    let none = PaneProcessEvent(pane: event.pane, process: nil)
    #expect(try Frame(.paneProcess, json: none).decode(PaneProcessEvent.self) == none)
}

@Test func watchFramesRoundTrip() throws {
    let request = WatchRequest(pane: UUID(), watch: true)
    #expect(try Frame(.watch, json: request).decode(WatchRequest.self) == request)
    let event = PaneWatchEvent(pane: UUID(), watching: false, refusal: "no command is running")
    #expect(try Frame(.paneWatch, json: event).decode(PaneWatchEvent.self) == event)
    #expect(FrameType.watch.rawValue == 22 && FrameType.paneWatch.rawValue == 23)
}

@Test func paneInfoWatchingIsOptionalOnTheWire() throws {
    let old = #"{"pane":"\#(UUID().uuidString)","cwd":"/tmp","pid":1}"#
    #expect(try JSONDecoder().decode(PaneInfo.self, from: Data(old.utf8)).watching == nil)
}
