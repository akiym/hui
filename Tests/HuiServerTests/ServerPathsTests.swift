import Foundation
import Testing

@testable import HuiServer

@Test func resolvesStateDirectory() {
    let home = URL(fileURLWithPath: "/Users/someone", isDirectory: true)
    let normal = ServerPaths.resolve(environment: [:], homeDirectory: home)
    #expect(normal.socket.path == "/Users/someone/.local/state/hui/huid.sock")
    #expect(normal.log.path == "/Users/someone/.local/state/hui/huid.log")
    #expect(normal.lock.path == "/Users/someone/.local/state/hui/huid.lock")
    let isolated = ServerPaths.resolve(environment: ["HUI_TEST_ROOT": "/tmp/hui-abc"], homeDirectory: home)
    #expect(isolated.socket.path == "/tmp/hui-abc/state/huid.sock")
    #expect(ServerPaths.resolve(environment: ["HUI_TEST_ROOT": ""], homeDirectory: home) == normal)
}

@Test func ensureDirectoryCreatesPrivateDirectory() throws {
    let root = URL(fileURLWithPath: "/tmp/hui-\(UUID().uuidString.prefix(8))", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let paths = ServerPaths(directory: root.appendingPathComponent("state"))
    try paths.ensureDirectory()
    let attrs = try FileManager.default.attributesOfItem(atPath: paths.directory.path)
    #expect((attrs[.posixPermissions] as? Int) == 0o700)
}

@Test func ensureDirectoryTightensAnExistingDirectory() throws {
    let root = URL(fileURLWithPath: "/tmp/hui-\(UUID().uuidString.prefix(8))", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let paths = ServerPaths(directory: root.appendingPathComponent("state"))
    try FileManager.default.createDirectory(
        at: paths.directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
    try paths.ensureDirectory()
    let attrs = try FileManager.default.attributesOfItem(atPath: paths.directory.path)
    #expect((attrs[.posixPermissions] as? Int) == 0o700)
}
