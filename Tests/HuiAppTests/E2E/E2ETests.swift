import Foundation
import HuiCore
import Testing

@testable import HuiServer
@testable import hui

/// 前景プロセス名はペインができてからシェルが exec するまでの間に nil から変わるので、同じシェルかの比較には使わない
private func withoutProcessNames(_ infos: [PaneInfo]) -> [PaneInfo] {
    infos.map { info in
        var copy = info
        copy.process = nil
        return copy
    }
}

@Suite(.serialized, .timeLimit(.minutes(2))) struct E2ETests {
    @Test func launchesWithoutConfigAndQuitsOnSigterm() async throws {
        let hui = try HuiProcess()
        defer { hui.cleanUp() }
        try await hui.launch()
        try await hui.waitUntilWindowAppears()
        #expect(!hui.stderrText.contains("alert:"))
        let status = try await hui.terminateGracefully()
        #expect(status == 0)
    }

    @Test func runsOutsideTheTestRunnersCoalitionAndLeavesNoJob() async throws {
        let hui = try HuiProcess()
        defer { hui.cleanUp() }
        try await hui.launch()
        try await hui.waitUntilWindowAppears()
        if hui.launchedViaLaunchd {
            let own = try #require(E2ELaunchd.resourceCoalition(of: getpid()))
            let app = try #require(E2ELaunchd.resourceCoalition(of: hui.pid))
            #expect(app != own)
        }
        #expect(try await hui.terminateGracefully() == 0)
        if let label = hui.jobLabel {
            #expect(!(try Launchctl.run(["list"])).contains(label))
        }
    }

    @Test func paneShellsRunInTheirOwnCoalitions() async throws {
        let hui = try HuiProcess()
        defer { hui.cleanUp() }
        try FileManager.default.createDirectory(
            at: hui.stateFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        let left = UUID()
        let right = UUID()
        let cwd = hui.root.path
        let tab = TabSnapshot(
            name: nil, focused: left, zoomed: nil,
            tree: .split(axis: .horizontal, ratio: 0.5, first: .pane(left), second: .pane(right)))
        let seeded = SessionSnapshot(
            workspaces: [WorkspaceSnapshot(cwd: cwd, tabs: [tab])], activeIndex: 0,
            panes: [left.uuidString: PaneSnapshot(cwd: cwd), right.uuidString: PaneSnapshot(cwd: cwd)])
        try seeded.encoded().write(to: hui.stateFile)
        try await hui.launch()
        try await hui.waitUntilWindowAppears()
        let server = try await hui.connectServer()
        var panes: [PaneInfo] = []
        try await hui.waitUntil("two panes in huid") {
            panes = try await server.list()
            return panes.count == 2 && panes.allSatisfy { $0.pid > 0 }
        }
        // huid.log は cleanUp で作業ディレクトリごと消えるので、分離に失敗した理由は失敗のメッセージに載せる
        let log = (try? String(contentsOf: hui.serverPaths.log, encoding: .utf8)) ?? ""
        let isolationFailures = log.split(separator: "\n")
            .filter { $0.contains("pane isolation unavailable") || $0.contains("could not isolate pane") }
            .joined(separator: "\n")
        if log.contains("pane isolation unavailable") {
            // BTM に拒まれる CI では huid が分離を諦めて直接起こすので、coalition は huid と同じになる。
            // 手元の Mac で諦めたなら分離を確かめられていないので、通さない
            if ProcessInfo.processInfo.environment["GITHUB_ACTIONS"] != "true" {
                Issue.record("huid gave up pane isolation:\n\(isolationFailures)")
            }
        } else {
            var coalitions = [
                try #require(E2ELaunchd.resourceCoalition(of: server.serverPID), "huid.log:\n\(isolationFailures)")
            ]
            for pane in panes {
                coalitions.append(
                    try #require(E2ELaunchd.resourceCoalition(of: pane.pid), "huid.log:\n\(isolationFailures)"))
            }
            #expect(
                Set(coalitions).count == coalitions.count,
                "huid and shells: \(coalitions)\nhuid.log:\n\(isolationFailures)")
        }
        #expect(try await hui.terminateGracefully() == 0)
        try await server.shutdown()
        let prefix = LaunchdJob.panePrefix(stateHash: LaunchdJob.stateHash(of: hui.serverPaths.directory))
        var remaining: [String] = []
        do {
            try await hui.waitUntil(seconds: 5, "pane jobs removed after huid shut down") {
                remaining = LaunchdJob.labels(in: try Launchctl.run(["list"]), prefix: prefix)
                return remaining.isEmpty
            }
        } catch let error as E2EError {
            throw E2EError("\(error.description)\nremaining pane jobs: \(remaining)")
        }
    }

    @Test func invalidConfigIsReportedOnStderrAndStillLaunches() async throws {
        let hui = try HuiProcess(writeShellConfig: false)
        defer { hui.cleanUp() }
        try FileManager.default.createDirectory(
            at: hui.configFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("[keys]\nbogus = \"prefix+q\"\n".utf8).write(to: hui.configFile)
        try await hui.launch()
        try await hui.waitUntilWindowAppears()
        #expect(
            hui.stderrText.contains(
                "alert: Could not load the configuration. Starting with the default settings.: [keys] unknown action 'bogus'"
            ))
        let status = try await hui.terminateGracefully()
        #expect(status == 0)
    }

    @Test func savesHomeWorkspaceWhenStartedWithoutState() async throws {
        let hui = try HuiProcess()
        defer { hui.cleanUp() }
        try await hui.launch()
        try await hui.waitUntilWindowAppears()
        let status = try await hui.terminateGracefully()
        #expect(status == 0)
        let saved = try SessionSnapshot.decode(try Data(contentsOf: hui.stateFile))
        #expect(saved.workspaces.map(\.cwd) == [NSHomeDirectory()])
        #expect(saved.workspaces.map(\.customName) == [nil])
        #expect(saved.workspaces.map(\.tabs.count) == [1])
        #expect(saved.activeIndex == 0)
        #expect(saved.panes.count == 1)
    }

    @Test func restoresSavedWorkspacesAndDropsMissingDirectories() async throws {
        let hui = try HuiProcess()
        defer { hui.cleanUp() }
        let a = hui.root.appending(path: "a")
        let b = hui.root.appending(path: "b")
        for directory in [a, b, hui.stateFile.deletingLastPathComponent()] {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        var panes: [String: PaneSnapshot] = [:]
        func workspace(_ cwd: String, _ name: String? = nil) -> WorkspaceSnapshot {
            let id = UUID()
            panes[id.uuidString] = PaneSnapshot(cwd: cwd)
            return WorkspaceSnapshot(
                cwd: cwd, customName: name, tabs: [TabSnapshot(name: nil, focused: id, zoomed: nil, tree: .pane(id))])
        }
        let workspaces = [
            workspace(a.path),
            workspace(hui.root.appending(path: "gone").path, "gone"),
            workspace(b.path, "bee"),
        ]
        let seeded = SessionSnapshot(workspaces: workspaces, activeIndex: 2, panes: panes)
        try seeded.encoded().write(to: hui.stateFile)
        try await hui.launch()
        try await hui.waitUntilWindowAppears()
        #expect(!hui.stderrText.contains("alert:"))
        let status = try await hui.terminateGracefully()
        #expect(status == 0)
        let saved = try SessionSnapshot.decode(try Data(contentsOf: hui.stateFile))
        #expect(saved.workspaces.map(\.cwd) == [a.path, b.path])
        #expect(saved.workspaces.map(\.customName) == [nil, "bee"])
        #expect(saved.workspaces.map(\.tabs.count) == [1, 1])
        #expect(saved.activeIndex == 1)
        #expect(saved.panes.count == saved.workspaces.count)
    }

    @Test func restartReconnectsToTheSameShells() async throws {
        let hui = try HuiProcess()
        defer { hui.cleanUp() }
        try await hui.launch()
        try await hui.waitUntilWindowAppears()
        #expect(!hui.stderrText.contains("alert:"))
        let server = try await hui.connectServer()
        var before: [PaneInfo] = []
        try await hui.waitUntil("pane in huid") {
            before = try await server.list()
            return before.count == 1 && before[0].pid > 0
        }
        #expect(try await hui.terminateGracefully() == 0)
        // huid は hui が終わっても残り、同じシェルを持ち続ける
        #expect(withoutProcessNames(try await server.list()) == withoutProcessNames(before))
        try await hui.launch()
        try await hui.waitUntilWindowAppears()
        // stderr は起動ごとに作り直すので、2 回目の起動が huid に繋げたかをこれだけで見られる
        #expect(!hui.stderrText.contains("alert:"))
        // huid に繋げずに素のシェルへ落ちた場合も pane 一覧は変わらないので、中継が動いていることを確かめる
        try await hui.waitUntil("hui-attach running under hui") { try hui.attachRelayPIDs().count == 1 }
        #expect(withoutProcessNames(try await server.list()) == withoutProcessNames(before))
        #expect(try await hui.terminateGracefully() == 0)
        let saved = try SessionSnapshot.decode(try Data(contentsOf: hui.stateFile))
        #expect(Array(saved.panes.keys) == [before[0].pane.uuidString])
        try await server.shutdown()
    }
}
