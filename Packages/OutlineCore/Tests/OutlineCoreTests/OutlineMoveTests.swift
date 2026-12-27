import Foundation
import Testing
@testable import OutlineCore

@Suite struct OutlineMoveTests {
    /// work(work a(work b), other), home
    private func fixture() -> (Outline, work: UUID, a: UUID, b: UUID, other: UUID, home: UUID) {
        var outline = Outline()
        let work = outline.insert(text: "work")
        let a = outline.insert(text: "work a", parent: work)
        let b = outline.insert(text: "work b", parent: a)
        let other = outline.insert(text: "other", parent: work)
        let home = outline.insert(text: "home")
        return (outline, work, a, b, other, home)
    }

    @Test func landsAtTheEndInOrder() {
        var (outline, work, a, _, other, home) = fixture()
        let moved = outline.move([a, home], toEndOf: work)
        #expect(moved)
        #expect(outline.children(of: work).map(\.id) == [other, a, home])
        let toTop = outline.move([other, a], toEndOf: nil)
        #expect(toTop)
        #expect(outline.children(of: nil).map(\.id) == [work, other, a])
    }

    @Test func refusesItselfItsChildrenAndWhereItIs() {
        var (outline, work, a, b, other, home) = fixture()
        #expect(!outline.canMove([a], under: a))
        #expect(!outline.canMove([a], under: b))
        #expect(!outline.canMove([a, other], under: work))
        #expect(!outline.canMove([home], under: nil))
        #expect(!outline.canMove([home], under: UUID()))
        #expect(outline.canMove([a, home], under: nil))
        let before = outline.revision
        let moved = outline.move([work], toEndOf: b)
        #expect(!moved)
        #expect(outline.revision == before)
    }

    @Test func destinationsLeaveOutWhatCannotTakeTheRows() {
        let (outline, work, a, b, other, home) = fixture()
        let search = OutlineSearch("work")
        #expect(outline.destinations(for: [home], matching: search, limit: 8) == [work, a, b])
        #expect(outline.destinations(for: [home], matching: search, limit: 2) == [work, a])
        #expect(outline.destinations(for: [a], matching: search, limit: 8) == [])
        // The parent it is in does not use up a place.
        #expect(outline.destinations(for: [other], matching: search, limit: 2) == [a, b])
    }
}
