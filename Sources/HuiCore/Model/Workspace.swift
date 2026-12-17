import Foundation

public struct Workspace: Equatable, Sendable {
    public let id: WorkspaceID
    public var customName: String?
    public var cwd: String
    public var tabs: [Tab]
    public var activeTabID: TabID

    init(cwd: String, tab: Tab) {
        id = WorkspaceID()
        customName = nil
        self.cwd = cwd
        tabs = [tab]
        activeTabID = tab.id
    }

    init(cwd: String, tabs: [Tab], activeTabID: TabID, customName: String?) {
        id = WorkspaceID()
        self.customName = customName
        self.cwd = cwd
        self.tabs = tabs
        self.activeTabID = activeTabID
    }
}
