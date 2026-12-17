import Foundation
import Testing

@testable import HuiCore

private func makeTempDir() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(
        "hui-gitrepo-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

@Test func gitRepoRootFindsNearestDotGitDirectoryWithHead() throws {
    let base = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: base) }
    let repo = base.appendingPathComponent("repo")
    try FileManager.default.createDirectory(at: repo.appendingPathComponent(".git"), withIntermediateDirectories: true)
    try "ref: refs/heads/main\n".write(to: repo.appendingPathComponent(".git/HEAD"), atomically: true, encoding: .utf8)
    let nested = repo.appendingPathComponent("a/b")
    try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
    #expect(GitRepo.root(containing: nested.path) == repo.path)
    #expect(GitRepo.root(containing: repo.path) == repo.path)
}

@Test func gitRepoRootAcceptsWorktreeGitFile() throws {
    let base = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: base) }
    let wt = base.appendingPathComponent("wt")
    try FileManager.default.createDirectory(at: wt, withIntermediateDirectories: true)
    try "gitdir: /somewhere/.git/worktrees/wt\n".write(
        to: wt.appendingPathComponent(".git"), atomically: true, encoding: .utf8)
    #expect(GitRepo.root(containing: wt.path) == wt.path)
}

@Test func gitRepoRootIgnoresDotGitWithoutHead() throws {
    let base = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: base) }
    let dir = base.appendingPathComponent("notrepo")
    try FileManager.default.createDirectory(at: dir.appendingPathComponent(".git"), withIntermediateDirectories: true)
    #expect(GitRepo.root(containing: dir.path) == nil)
}

@Test func gitRepoRootReturnsNilForMissingPath() {
    #expect(GitRepo.root(containing: "/nonexistent/hui/path") == nil)
}

@Test func gitRepoRootResolvesDotDotSegmentsWithoutHanging() throws {
    let base = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: base) }
    let repo = base.appendingPathComponent("repo")
    try FileManager.default.createDirectory(at: repo.appendingPathComponent(".git"), withIntermediateDirectories: true)
    try "ref: refs/heads/main\n".write(to: repo.appendingPathComponent(".git/HEAD"), atomically: true, encoding: .utf8)
    let nested = repo.appendingPathComponent("a/b")
    try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
    #expect(GitRepo.root(containing: nested.path + "/..") == repo.path)
}

@Test func gitRepoRootResolvesTrailingDotSegment() throws {
    let base = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: base) }
    let repo = base.appendingPathComponent("repo")
    try FileManager.default.createDirectory(at: repo.appendingPathComponent(".git"), withIntermediateDirectories: true)
    try "ref: refs/heads/main\n".write(to: repo.appendingPathComponent(".git/HEAD"), atomically: true, encoding: .utf8)
    #expect(GitRepo.root(containing: repo.path + "/.") == repo.path)
}

@Test func gitRepoRootReturnsNilWhenDotGitFileLacksGitdirPrefix() throws {
    let base = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: base) }
    let dir = base.appendingPathComponent("bogus")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    try "not a gitdir pointer\n".write(to: dir.appendingPathComponent(".git"), atomically: true, encoding: .utf8)
    #expect(GitRepo.root(containing: dir.path) == nil)
}
