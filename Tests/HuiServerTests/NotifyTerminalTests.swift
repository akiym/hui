import Foundation
import Testing

@testable import HuiDaemon
@testable import HuiServer

// ChildProcess.run はシグナルの処理をプロセス全体で退避・復元するので、ChildProcessTests と並行に走らせない(.serialized の親の下に置く)
extension ChildProcessTests {
    struct NotifyTerminalTests {
        private struct Fixture {
            let directory: URL
            let tty: URL
            let paths: ServerPaths

            let pane: UUID

            init(paths: ServerPaths, pane: UUID) throws {
                directory = try shortTemporaryDirectory()
                tty = directory.appendingPathComponent("tty")
                FileManager.default.createFile(atPath: tty.path, contents: nil)
                self.paths = paths
                self.pane = pane
            }

            // #expect(try ...) は withFixture のクロージャの中だと throws と見なされず落ちるので、読めなければ空として返す
            func reports(at url: URL? = nil) -> [ProgramStatusReport] {
                let data = (try? Data(contentsOf: url ?? tty)) ?? Data()
                return (try? VTTerminal(cols: 20, rows: 4, scrollbackLines: 100))?.write(data).reports ?? []
            }

            /// 実行ファイルを書くと、並列のテストが fork した子が書き込み fd を持ったまま exec して ETXTBSY になることがある。symlink にして避ける
            func executable(_ name: String) throws -> String {
                let url = directory.appendingPathComponent(name)
                let target = ["/usr/bin/true", "/bin/true"].first { FileManager.default.isExecutableFile(atPath: $0) }!
                try FileManager.default.createSymbolicLink(atPath: url.path, withDestinationPath: target)
                return url.path
            }

            var ttyIsEmpty: Bool { ((try? Data(contentsOf: tty)) ?? Data([0])).isEmpty }

            func run(
                _ command: [String], environment: [String: String]? = nil, ttyPath: String? = nil,
                isForeground: @escaping (Int32) -> Bool = { _ in true },
                stderr: @escaping (String) -> Void = { _ in }
            ) async -> HuiServer.ExitStatus {
                var options = NotifyOptions()
                options.command = command
                return await NotifyCommand.run(
                    options, environment: environment ?? ["HUI_PANE": pane.uuidString], paths: paths,
                    clientName: "test", readStdin: { "" }, stderr: stderr,
                    ttyPath: ttyPath ?? tty.path, isForeground: isForeground)
            }
        }

        /// huictl は huid の list でペインに記録が無いことを確かめるので、本物の huid とそのペインを立てる
        private func withFixture(_ body: (Fixture, ServerClient, RelayHarness) async throws -> Void) async throws {
            try await withRelays { relays, client in
                let pane = UUID()
                let relay = relays.attach(pane)
                _ = try await relay.waitForAttach()
                let f = try Fixture(paths: relays.paths, pane: pane)
                defer { try? FileManager.default.removeItem(at: f.directory) }
                try await body(f, client, relay)
            }
        }

        @Test func wrappedCommandIsWorkingWhileItRuns() async throws {
            try await withFixture { f, _, _ in
                let snapshot = f.directory.appendingPathComponent("snapshot")
                let status = await f.run(["sh", "-c", "cp \"$0\" \"$1\"", f.tty.path, snapshot.path])
                #expect(status == .exited(0))
                let working = ProgramStatusReport(state: "working", id: nil, app: "sh")
                #expect(f.reports(at: snapshot) == [working])
                #expect(f.reports() == [working, ProgramStatusReport(state: "clear", id: nil)])
            }
        }

        @Test func clearIsSkippedWhenNoLongerInTheForeground() async throws {
            try await withFixture { f, _, _ in
                var calls = 0
                // 1 回目は書く前の確認、2 回目は working の書き込み、3 回目は clear の前
                let status = await f.run(
                    ["true"],
                    isForeground: { _ in
                        calls += 1
                        return calls <= 2
                    })
                #expect(status == .exited(0))
                #expect(calls == 3)
                #expect(f.reports() == [ProgramStatusReport(state: "working", id: nil, app: "true")])
            }
        }

        @Test func wrappedCommandSkipsTheTerminalWhenNotInThePane() async throws {
            try await withFixture { f, _, _ in
                _ = await f.run(["true"], environment: [:])
                #expect(f.ttyIsEmpty)
            }
        }

        @Test func wrappedCommandSkipsTheTerminalWhenInTheBackground() async throws {
            try await withFixture { f, _, _ in
                _ = await f.run(["true"], isForeground: { _ in false })
                #expect(f.ttyIsEmpty)
            }
        }

        @Test func wrappedCommandSkipsTheTerminalWithoutOne() async throws {
            try await withFixture { f, _, _ in
                var err = ""
                let status = await f.run(["sh", "-c", "exit 3"], ttyPath: "/nonexistent/tty", stderr: { err += $0 })
                #expect(status == .exited(3))
                #expect(!err.contains("no controlling terminal"))
            }
        }

        @Test func wrappedAgentIsLeftToReportItself() async throws {
            try await withFixture { f, _, _ in
                let status = await f.run([try f.executable("claude")])
                #expect(status == .exited(0))
                #expect(f.ttyIsEmpty)
            }
        }

        @Test func appThatBreaksTheNameRuleIsDropped() async throws {
            try await withFixture { f, _, _ in
                _ = await f.run([try f.executable("a b")])
                let reports = f.reports()
                #expect(
                    reports == [
                        ProgramStatusReport(state: "working", id: nil), ProgramStatusReport(state: "clear", id: nil),
                    ])
            }
        }

        @Test func missingCommandStillClears() async throws {
            try await withFixture { f, _, _ in
                let status = await f.run(["/nonexistent/x"])
                #expect(status == .exited(127))
                #expect(
                    f.reports() == [
                        ProgramStatusReport(state: "working", id: nil, app: "x"),
                        ProgramStatusReport(state: "clear", id: nil),
                    ])
            }
        }

        @Test func existingRecordIsNeitherOverwrittenNorCleared() async throws {
            try await withFixture { f, client, relay in
                let statuses = Box<[PaneStatusEvent]>([])
                client.onPaneStatus = { statuses.value.append($0) }
                relay.type("printf '\\033]7501;state=blocked:app=make\\007'\n")
                try await waitUntil("blocked record") {
                    statuses.value.contains { $0.pane == f.pane && $0.status?.state == "blocked" }
                }
                let status = await f.run(["true"])
                #expect(status == .exited(0))
                #expect(f.ttyIsEmpty)
                #expect(try await listedStatus(client, f.pane)?.state == "blocked")
            }
        }

        @Test func nothingIsWrittenWithoutHuid() async throws {
            let directory = try shortTemporaryDirectory()
            defer { try? FileManager.default.removeItem(at: directory) }
            let f = try Fixture(
                paths: ServerPaths(directory: directory.appendingPathComponent("state", isDirectory: true)),
                pane: UUID())
            defer { try? FileManager.default.removeItem(at: f.directory) }
            let status = await f.run(["sh", "-c", "exit 3"])
            #expect(status == .exited(3))
            #expect(f.ttyIsEmpty)
        }

        @Test func unlistedPaneIsLeftAlone() async throws {
            try await withFixture { f, _, _ in
                _ = await f.run(["true"], environment: ["HUI_PANE": UUID().uuidString])
                #expect(f.ttyIsEmpty)
            }
        }
    }
}
