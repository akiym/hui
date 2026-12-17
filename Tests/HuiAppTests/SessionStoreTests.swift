import Foundation
import HuiCore
import Testing

@testable import hui

@Suite struct SessionStoreTests {
    @Test func missingFileLoadsNil() throws {
        let directory = try shortTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        #expect(SessionStore(file: directory.appending(path: "session.json")).load() == nil)
    }

    @Test func brokenFileLoadsNil() throws {
        let directory = try shortTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appending(path: "session.json")
        try Data("{\"version\": 1, \"workspaces\": ".utf8).write(to: file)
        #expect(SessionStore(file: file).load() == nil)
        try Data("{\"version\": 9, \"active\": 0, \"workspaces\": []}".utf8).write(to: file)
        #expect(SessionStore(file: file).load() == nil)
    }

    @Test func saveCreatesDirectoryAndRoundTrips() throws {
        let directory = try shortTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = SessionStore(file: directory.appending(path: "state/nested/session.json"))
        let a = UUID()
        let b = UUID()
        let snapshot = SessionSnapshot(
            workspaces: [
                WorkspaceSnapshot(cwd: "/a", tabs: [TabSnapshot(name: nil, focused: a, zoomed: nil, tree: .pane(a))]),
                WorkspaceSnapshot(
                    cwd: "/b", customName: "bee",
                    tabs: [TabSnapshot(name: nil, focused: b, zoomed: nil, tree: .pane(b))]),
            ],
            activeIndex: 1,
            panes: [a.uuidString: PaneSnapshot(cwd: "/a"), b.uuidString: PaneSnapshot(cwd: "/b")])
        store.save(snapshot)
        #expect(store.load() == snapshot)
    }

    @Test func saveKeepsTheStateDirectoryAndFilePrivate() throws {
        let directory = try shortTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appending(path: "state/session.json")
        let pane = UUID()
        let snapshot = SessionSnapshot(
            workspaces: [
                WorkspaceSnapshot(
                    cwd: "/a", tabs: [TabSnapshot(name: nil, focused: pane, zoomed: nil, tree: .pane(pane))])
            ],
            activeIndex: 0,
            panes: [pane.uuidString: PaneSnapshot(cwd: "/a")])
        let store = SessionStore(file: file)
        store.save(snapshot)
        // 2 回目は既にあるファイルを置き換える経路
        store.save(snapshot)
        let fm = FileManager.default
        let fileMode = try fm.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int
        #expect(fileMode == 0o600)
        let directoryMode =
            try fm.attributesOfItem(atPath: file.deletingLastPathComponent().path)[.posixPermissions] as? Int
        #expect(directoryMode == 0o700)
    }
}
