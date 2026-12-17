import Foundation
import Testing

@testable import HuiCore

@Suite struct SpaceTreeTests {
    let a = WorkspaceID(), b = WorkspaceID(), c = WorkspaceID()

    @Test func flatTreeListsLeavesAndRowsAtDepthZero() {
        let t = SpaceTree(spaces: [a, b, c])
        #expect(t.leaves == [a, b, c])
        #expect(t.rows.map(\.depth) == [0, 0, 0])
        #expect(t.parent(of: .space(a)) == nil)
    }

    @Test func wrapPutsDirectoryAtSpacePositionWithSingleChild() {
        var t = SpaceTree(spaces: [a, b, c])
        let dir = SpaceDirectory(name: "d")
        t.wrap(b, in: dir)
        guard case .directory = t.nodes[1] else {
            Issue.record("2番目が directory ではない")
            return
        }
        #expect(t.children(of: dir.id) == [.space(b)])
        #expect(t.leaves == [a, b, c])
        #expect(
            t.rows == [
                SidebarRow(node: .space(a), depth: 0),
                SidebarRow(node: .directory(dir.id), depth: 0),
                SidebarRow(node: .space(b), depth: 1),
                SidebarRow(node: .space(c), depth: 0),
            ])
    }

    @Test func collapsedDirectoryHidesDescendantsFromRows() {
        var t = SpaceTree(spaces: [a, b, c])
        let dir = SpaceDirectory(name: "d")
        t.wrap(b, in: dir)
        t.toggle(dir.id)
        #expect(
            t.rows == [
                SidebarRow(node: .space(a), depth: 0),
                SidebarRow(node: .directory(dir.id), depth: 0),
                SidebarRow(node: .space(c), depth: 0),
            ])
        #expect(!t.isVisible(b))
        #expect(t.isVisible(a))
        #expect(t.leaves == [a, b, c])
    }

    @Test func nestedDirectoriesReportAncestors() {
        var t = SpaceTree(spaces: [a, b, c])
        let outer = SpaceDirectory(name: "outer")
        let inner = SpaceDirectory(name: "inner")
        t.wrap(b, in: outer)
        t.wrap(b, in: inner)
        #expect(t.ancestors(of: .space(b)) == [inner.id, outer.id])
        #expect(t.parent(of: .directory(inner.id)) == outer.id)
    }

    @Test func revealOpensEveryCollapsedAncestor() {
        var t = SpaceTree(spaces: [a, b, c])
        let outer = SpaceDirectory(name: "outer", collapsed: true)
        let inner = SpaceDirectory(name: "inner", collapsed: true)
        t.wrap(b, in: outer)
        t.wrap(b, in: inner)
        #expect(!t.isVisible(b))
        t.reveal(b)
        #expect(t.directory(outer.id)?.collapsed == false)
        #expect(t.directory(inner.id)?.collapsed == false)
        #expect(t.isVisible(b))
    }

    @Test func createDirectoryAppendsToParent() {
        var t = SpaceTree(spaces: [a, b, c])
        let d1 = SpaceDirectory(name: "d1")
        let d2 = SpaceDirectory(name: "d2")
        t.createDirectory(d1, in: nil)
        #expect(t.children(of: nil).last == .directory(d1.id))
        t.createDirectory(d2, in: d1.id)
        #expect(t.children(of: d1.id) == [.directory(d2.id)])
    }

    @Test func renameIgnoresEmptyName() {
        var t = SpaceTree(spaces: [a])
        let d = SpaceDirectory(name: "d")
        t.createDirectory(d, in: nil)
        t.rename(d.id, to: "")
        #expect(t.directory(d.id)?.name == "d")
        t.rename(d.id, to: "work")
        #expect(t.directory(d.id)?.name == "work")
    }

    @Test func dissolveExpandsChildrenInPlaceAndLiftsNestedDirectory() {
        var t = SpaceTree(spaces: [a, b, c])
        let outer = SpaceDirectory(name: "outer")
        let inner = SpaceDirectory(name: "inner")
        t.createDirectory(outer, in: nil)
        t.createDirectory(inner, in: outer.id)
        t.move(.space(b), to: outer.id, at: 0)
        t.move(.space(c), to: inner.id, at: 0)
        #expect(t.children(of: nil) == [.space(a), .directory(outer.id)])
        t.dissolve(outer.id)
        #expect(t.children(of: nil) == [.space(a), .space(b), .directory(inner.id)])
        #expect(t.leaves == [a, b, c])
    }

    @Test func deleteOnlyRemovesEmptyDirectory() {
        var t = SpaceTree(spaces: [a, b, c])
        let full = SpaceDirectory(name: "full")
        let empty = SpaceDirectory(name: "empty")
        t.wrap(a, in: full)
        t.createDirectory(empty, in: nil)
        let ok1 = t.delete(full.id)
        #expect(ok1 == false)
        #expect(t.directory(full.id) != nil)
        let ok2 = t.delete(empty.id)
        #expect(ok2 == true)
        #expect(t.directory(empty.id) == nil)
    }

    @Test func moveSpaceIntoDirectoryEndAndBackToTopLevel() {
        var t = SpaceTree(spaces: [a, b, c])
        let d = SpaceDirectory(name: "d")
        t.createDirectory(d, in: nil)
        let ok3 = t.move(.space(a), to: d.id, at: 100)
        #expect(ok3)
        #expect(t.children(of: d.id) == [.space(a)])
        #expect(t.leaves == [b, c, a])
        let ok4 = t.move(.space(a), to: nil, at: 0)
        #expect(ok4)
        #expect(t.leaves == [a, b, c])
        #expect(t.children(of: d.id).isEmpty)
    }

    @Test func moveDirectoryCarriesChildren() {
        var t = SpaceTree(spaces: [a, b, c])
        let d = SpaceDirectory(name: "d")
        t.wrap(b, in: d)
        let ok5 = t.move(.directory(d.id), to: nil, at: 2)
        #expect(ok5)
        #expect(t.children(of: nil) == [.space(a), .space(c), .directory(d.id)])
        #expect(t.leaves == [a, c, b])
    }

    @Test func moveRefusesSelfAndDescendantAndUnknown() {
        var t = SpaceTree(spaces: [a, b, c])
        let outer = SpaceDirectory(name: "outer")
        let inner = SpaceDirectory(name: "inner")
        t.wrap(b, in: outer)
        t.createDirectory(inner, in: outer.id)
        let before = t
        let ok6 = t.move(.directory(outer.id), to: outer.id, at: 0)
        #expect(ok6 == false)
        let ok7 = t.move(.directory(outer.id), to: inner.id, at: 0)
        #expect(ok7 == false)
        let ok8 = t.move(.space(WorkspaceID()), to: nil, at: 0)
        #expect(ok8 == false)
        #expect(t == before)
    }

    @Test func moveClampsIndex() {
        var t = SpaceTree(spaces: [a, b, c])
        let ok9 = t.move(.space(c), to: nil, at: -5)
        #expect(ok9)
        #expect(t.leaves.first == c)
        let ok10 = t.move(.space(c), to: nil, at: 99)
        #expect(ok10)
        #expect(t.leaves.last == c)
    }

    @Test func insertAndRemoveSpace() {
        var t = SpaceTree(spaces: [a, b, c])
        let d = SpaceDirectory(name: "d")
        t.createDirectory(d, in: nil)
        let x = WorkspaceID()
        t.insertSpace(x, in: d.id, at: 0)
        #expect(t.children(of: d.id).first == .space(x))
        t.removeSpace(x)
        #expect(!t.contains(.space(x)))
    }

    @Test func insertSpaceWithUnknownParentAppendsToTopLevel() {
        var t = SpaceTree(spaces: [a, b, c])
        let x = WorkspaceID()
        t.insertSpace(x, in: DirectoryID(), at: 0)
        #expect(t.children(of: nil).last == .space(x))
        #expect(t.leaves.last == x)
    }
}
