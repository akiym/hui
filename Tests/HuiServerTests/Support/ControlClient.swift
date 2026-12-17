import Foundation

@testable import HuiServer

func connect(_ paths: ServerPaths) async throws -> ServerClient {
    try await ServerClient.connect(
        socketPath: paths.socket.path, client: "test", callbackQueue: DispatchQueue(label: "test-control-client"))
}

/// 届いたイベントを順に溜める
func collectExits(on client: ServerClient) -> Box<[PaneExitedEvent]> {
    let events = Box<[PaneExitedEvent]>([])
    client.onPaneExited = { events.value.append($0) }
    return events
}

func collectStatus(on client: ServerClient) -> Box<[PaneStatusEvent]> {
    let events = Box<[PaneStatusEvent]>([])
    client.onPaneStatus = { events.value.append($0) }
    return events
}

func collectProcess(on client: ServerClient) -> Box<[PaneProcessEvent]> {
    let events = Box<[PaneProcessEvent]>([])
    client.onPaneProcess = { events.value.append($0) }
    return events
}

func collectWatch(on client: ServerClient) -> Box<[PaneWatchEvent]> {
    let events = Box<[PaneWatchEvent]>([])
    client.onPaneWatch = { events.value.append($0) }
    return events
}

func collectNotify(on client: ServerClient) -> Box<[NotifyEvent]> {
    let events = Box<[NotifyEvent]>([])
    client.onNotify = { events.value.append($0) }
    return events
}

final class Box<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: T
    init(_ value: T) { stored = value }
    var value: T {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}
