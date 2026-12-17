import Testing

@testable import HuiCore

@Test func workspaceLabelUsesTildeForHome() {
    #expect(WorkspaceLabel.make(cwd: "/Users/x", home: "/Users/x", repoRoot: nil) == "~")
    #expect(WorkspaceLabel.make(cwd: "/Users/x/", home: "/Users/x", repoRoot: nil) == "~")
}

@Test func workspaceLabelUsesRepoRootName() {
    #expect(
        WorkspaceLabel.make(cwd: "/Users/x/src/hui/Sources", home: "/Users/x", repoRoot: "/Users/x/src/hui") == "hui")
}

@Test func workspaceLabelFallsBackToDirectoryName() {
    #expect(WorkspaceLabel.make(cwd: "/tmp/project", home: "/Users/x", repoRoot: nil) == "project")
    #expect(WorkspaceLabel.make(cwd: "/tmp/project/", home: "/Users/x", repoRoot: nil) == "project")
    #expect(WorkspaceLabel.make(cwd: "/", home: "/Users/x", repoRoot: nil) == "/")
}

@Test func workspaceLabelPrefersHomeOverRepoRoot() {
    #expect(WorkspaceLabel.make(cwd: "/Users/x", home: "/Users/x", repoRoot: "/Users/x") == "~")
}
