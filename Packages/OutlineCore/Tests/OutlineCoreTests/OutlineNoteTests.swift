import Foundation
import Testing
@testable import OutlineCore

struct OutlineNoteTests {
    @Test func searchFindsNotes() {
        var outline = Outline()
        let bank = outline.insert(text: "Call the bank")
        outline.insert(text: "Buy milk")
        outline.setNote("Ask about the late fee\n#money", for: bank)

        #expect(outline.visibleRows(matching: OutlineSearch("late fee")).map(\.id) == [bank])
        // One word in the text and one in the note.
        #expect(outline.matches(bank, OutlineSearch("bank fee")))
        #expect(outline.matchCount(matching: OutlineSearch("#money")) == 1)
        #expect(outline.tagCounts().map(\.name) == ["money"])

        outline.setText("Call them", for: bank)
        #expect(outline.matches(bank, OutlineSearch("fee")))
        outline.setNote("", for: bank)
        #expect(!outline.matches(bank, OutlineSearch("fee")))
        #expect(outline.tagCounts().isEmpty)
    }

    @Test func searchFindsNotesAfterLoading() {
        let node = OutlineNode(text: "a", note: "hidden")
        #expect(Outline(nodes: [node]).matches(node.id, OutlineSearch("hidden")))
    }

    @Test func settingTheSameNoteChangesNothing() {
        var outline = Outline()
        let id = outline.insert(text: "a")
        outline.setNote("n", for: id)
        let revision = outline.revision
        outline.setNote("n", for: id)
        #expect(outline.revision == revision)
    }

    @Test func splittingKeepsTheNoteWithTheFirstHalf() {
        var outline = Outline()
        let id = outline.insert(text: "ab")
        outline.setNote("n", for: id)
        let second = outline.split(id, atUTF16Offset: 1)
        #expect(outline[id]?.note == "n")
        #expect(outline[second]?.note == "")
    }

    @Test(arguments: [("", "n", "n"), ("m", "", "m"), ("m", "n", "m\nn"), ("m", " \n", "m")])
    func mergingKeepsBothNotes(above: String, below: String, joined: String) {
        var outline = Outline()
        let first = outline.insert(text: "a")
        let second = outline.insert(text: "b")
        outline.setNote(above, for: first)
        outline.setNote(below, for: second)
        _ = outline.mergeWithPrevious(second)
        #expect(outline[first]?.note == joined)
    }

    @Test func markdownHasNotes() {
        var outline = Outline()
        let id = outline.insert(text: "a", kind: .task)
        outline.insert(text: "b", parent: id)
        outline.setNote("one\n\ntwo", for: id)
        #expect(outline.markdown(of: [id]) == "- [ ] a\n  one\n  two\n  - b")
    }

    @Test func opmlKeepsNotes() throws {
        var outline = Outline()
        let id = outline.insert(text: "a")
        outline.setNote("one\n\n\"two\" & three", for: id)
        let data = OutlineExchange.data(for: [id], in: outline, as: .opml, title: "t")
        #expect(try OutlineExchange.nodes(from: data, isOPML: true).map(\.note) == ["one\n\n\"two\" & three"])
    }

    @Test func previewIsOneLine() {
        let none = OutlineSearch()
        #expect(none.preview(of: "\n one\n\n two ") == "one two")
        #expect(none.preview(of: " \n") == "")
        #expect(none.preview(of: String(repeating: "x", count: 5000)).count == 400)
    }

    @Test func previewStartsNearTheMatch() {
        let note = "Account ending 1234, opened in the spring. Ask about the late fee from March"
        #expect(OutlineSearch("late").preview(of: note) == "…spring. Ask about the late fee from March")
        #expect(OutlineSearch("account").preview(of: note) == note)
        #expect(OutlineSearch("zebra").preview(of: note) == note)
        #expect(OutlineSearch("b").preview(of: String(repeating: "a", count: 100) + "b") == "…b")
    }
}
