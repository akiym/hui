import Foundation

public struct PaneID: Hashable, Sendable {
    let rawValue: UUID
    public init() { rawValue = UUID() }
    public init(uuid: UUID) { rawValue = uuid }
    public var uuid: UUID { rawValue }
}

public struct TabID: Hashable, Sendable {
    let rawValue: UUID
    public init() { rawValue = UUID() }
}

public struct WorkspaceID: Hashable, Sendable {
    let rawValue: UUID
    public init() { rawValue = UUID() }
}

public struct DirectoryID: Hashable, Sendable {
    let rawValue: UUID
    public init() { rawValue = UUID() }
}
