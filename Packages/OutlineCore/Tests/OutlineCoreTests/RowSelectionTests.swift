import Foundation
import Testing
@testable import OutlineCore

/// a, b(b1, b2(b2x)), c, d
private struct Fixture {
    var outline = Outline()
    let a, b, b1, b2, b2x, c, d: UUID

    init() {
        a = outline.insert(text: "a")
        b = outline.insert(text: "b")
        b1 = outline.insert(text: "b1", parent: b)
        b2 = outline.insert(text: "b2", parent: b)
        b2x = outline.insert(text: "b2x", parent: b2)
        c = outline.insert(text: "c")
        d = outline.insert(text: "d")
    }

    var shape: String { Self.shape(outline) }

    static func shape(_ outline: Outline) -> String {
        outline.visibleRows().map { String(repeating: ".", count: $0.depth) + (outline[$0.id]?.text ?? "") }
            .joined(separator: " ")
    }
}

@Suite struct RowSelectionTests {
    @Test func extendingPassesOverRowsUnderASelectedRow() {
        let f = Fixture()
        let rows = f.outline.visibleRows()
        var selection = RowSelection(f.b)
        selection.extend(down: true, in: rows, of: f.outline)
        #expect(selection.head == f.c)
        selection.extend(down: false, in: rows, of: f.outline)
        #expect(selection.head == f.b2x)
        selection = RowSelection(anchor: f.b, head: f.b2x)
        selection.extend(down: false, in: rows, of: f.outline)
        #expect(selection.head == f.b)
    }

    @Test func extendingStopsAtTheEnds() {
        let f = Fixture()
        let rows = f.outline.visibleRows()
        var selection = RowSelection(f.d)
        selection.extend(down: true, in: rows, of: f.outline)
        #expect(selection == RowSelection(f.d))
        selection = RowSelection(f.a)
        selection.extend(down: false, in: rows, of: f.outline)
        #expect(selection == RowSelection(f.a))
        selection = RowSelection(anchor: f.c, head: f.b2x)
        selection.extend(down: true, in: rows, of: f.outline)
        #expect(selection == RowSelection(f.c))
    }

    @Test func topmostLeavesOutDescendants() {
        let f = Fixture()
        #expect(f.outline.topmost(of: [f.b1, f.b2, f.b2x, f.c]) == [f.b1, f.b2, f.c])
        #expect(f.outline.topmost(of: [f.b, f.b1, f.b2x]) == [f.b])
    }
}

@Suite struct SeveralRowsTests {
    @Test func indentsAndOutdentsInOrder() {
        var f = Fixture()
        do { let changed = f.outline.indent([f.c, f.d]); #expect(changed) }
        #expect(f.shape == "a b .b1 .b2 ..b2x .c .d")
        do { let changed = f.outline.outdent([f.c, f.d]); #expect(changed) }
        #expect(f.shape == "a b .b1 .b2 ..b2x c d")
    }

    @Test func outdentingSeveralRowsKeepsTheRowsBelowInPlace() {
        var f = Fixture()
        f.outline.insert(text: "b3", parent: f.b)
        do { let changed = f.outline.outdent([f.b1, f.b2]); #expect(changed) }
        #expect(f.shape == "a b b1 b2 .b2x .b3 c d")
    }

    @Test func firstRowThatCannotIndentHoldsTheRest() {
        var f = Fixture()
        do { let changed = f.outline.indent([f.a, f.b]); #expect(!changed) }
        #expect(f.shape == "a b .b1 .b2 ..b2x c d")
    }

    @Test func movesAsABlockAndStopsAtTheEdge() {
        var f = Fixture()
        do { let changed = f.outline.moveUp([f.c, f.d]); #expect(changed) }
        #expect(f.shape == "a c d b .b1 .b2 ..b2x")
        do { let changed = f.outline.moveUp([f.c, f.d]); #expect(changed) }
        do { let changed = f.outline.moveUp([f.c, f.d]); #expect(!changed) }
        #expect(f.shape == "c d a b .b1 .b2 ..b2x")
        do { let changed = f.outline.moveDown([f.c, f.d]); #expect(changed) }
        #expect(f.shape == "a c d b .b1 .b2 ..b2x")
        do { let changed = f.outline.moveDown([f.c, f.d]); #expect(changed) }
        do { let changed = f.outline.moveDown([f.c, f.d]); #expect(!changed) }
    }

    @Test func completesTasksAndLeavesHeadingsAlone() {
        var f = Fixture()
        f.outline.setKind(.task, for: f.b1)
        f.outline.setKind(.task, for: f.b2)
        f.outline.toggleCompleted(f.b1)
        f.outline.toggleCompleted([f.b, f.b1, f.b2])
        #expect(f.outline[f.b]?.isCompleted == false)
        #expect(f.outline[f.b1]?.isCompleted == true)
        #expect(f.outline[f.b2]?.isCompleted == true)
        f.outline.toggleCompleted([f.b, f.b1, f.b2])
        #expect(f.outline[f.b1]?.isCompleted == false)
    }

    @Test func dropsAtTheLevelAskedFor() {
        let f = Fixture()
        let rows = f.outline.visibleRows()
        func target(_ gap: Int, _ depth: Int, _ ids: [UUID]) -> Outline.DropTarget {
            f.outline.dropTarget(gap: gap, depth: depth, moving: ids, in: rows)
        }
        #expect(target(0, 5, [f.d]) == .init(parent: nil, after: nil, depth: 0))
        // Below b2x every level from the top down to its children is open.
        #expect(target(5, 0, [f.d]) == .init(parent: nil, after: f.b, depth: 0))
        #expect(target(5, 1, [f.d]) == .init(parent: f.b, after: f.b2, depth: 1))
        #expect(target(5, 9, [f.d]) == .init(parent: f.b2x, after: nil, depth: 3))
        // Between a parent and its first child there is one level only.
        #expect(target(2, 0, [f.d]) == .init(parent: f.b, after: nil, depth: 1))
        // Inside the rows being moved, the rows around them count.
        #expect(target(3, 0, [f.b]) == .init(parent: nil, after: f.a, depth: 0))
        #expect(target(3, 1, [f.b]) == .init(parent: f.a, after: nil, depth: 1))
    }

    @Test func dropsBesideACollapsedRowNotInIt() {
        var f = Fixture()
        f.outline.toggleCollapsed(f.b)
        let target = f.outline.dropTarget(gap: 2, depth: 4, moving: [f.d], in: f.outline.visibleRows())
        #expect(target == .init(parent: nil, after: f.b, depth: 0))
    }

    @Test func movesSeveralRowsToATarget() {
        var f = Fixture()
        do { let changed = f.outline.move([f.a, f.c], to: .init(parent: f.b, after: f.b1, depth: 1)); #expect(changed) }
        #expect(f.shape == "b .b1 .a .c .b2 ..b2x d")
        let revision = f.outline.revision
        do { let changed = f.outline.move([f.a, f.c], to: .init(parent: f.b, after: f.b1, depth: 1)); #expect(!changed) }
        do { let changed = f.outline.move([f.b], to: .init(parent: f.b2, after: nil, depth: 2)); #expect(!changed) }
        #expect(f.outline.revision == revision)
    }

    /// Every drop anywhere keeps every row, and lands where the target says.
    @Test func everyDropKeepsTheOutlineWhole() {
        let f = Fixture()
        let rows = f.outline.visibleRows()
        for ids in rows.map({ [$0.id] }) + [[f.b1, f.b2], [f.b2, f.c], [f.a, f.b]] {
            for gap in 0...rows.count {
                for depth in 0...4 {
                    var outline = f.outline
                    let target = outline.dropTarget(gap: gap, depth: depth, moving: ids, in: rows)
                    outline.move(ids, to: target)
                    let after = outline.visibleRows()
                    #expect(after.count == rows.count)
                    #expect(after.first { $0.id == ids[0] }?.depth == target.depth)
                }
            }
        }
    }

    @Test func copiesKeepEverythingButTheirIDs() {
        var f = Fixture()
        let due = Date(timeIntervalSinceReferenceDate: 1000)
        f.outline.setKind(.task, for: f.b2x)
        f.outline.setDueDate(due, for: f.b2x)
        let copied = f.outline.subtrees(of: [f.b, f.c])
        f.outline.delete([f.b, f.c])
        #expect(f.shape == "a d")
        let new = f.outline.insertCopies(of: copied, parent: nil, at: 1)
        #expect(new.count == 2)
        #expect(!new.contains(f.b))
        #expect(f.shape == "a b .b1 .b2 ..b2x c d")
        #expect(f.outline.allNodes.first { $0.text == "b2x" }?.dueDate == due)
    }

    @Test func markdownReadsBackAsTheSameOutline() {
        var f = Fixture()
        f.outline.setKind(.task, for: f.b1)
        f.outline.toggleCompleted(f.b1)
        let text = f.outline.markdown(of: [f.b, f.c])
        #expect(text == "- b\n  - [x] b1\n  - b2\n    - b2x\n- c")
        #expect(OutlinePaste.parse(text).map(\.depth) == [0, 1, 1, 2, 0])
    }
}
