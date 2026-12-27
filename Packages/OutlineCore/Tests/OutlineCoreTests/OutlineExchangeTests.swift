import Foundation
import Testing
@testable import OutlineCore

@Suite struct OutlineExchangeTests {
    private func shape(_ nodes: [OutlineNode]) -> [String] {
        var outline = Outline()
        _ = outline.insertCopies(of: nodes, parent: nil, at: 0)
        return outline.visibleRows().map { row in
            let node = outline[row.id]!
            let box = node.kind == .task ? (node.isCompleted ? "[x]" : "[ ]") : (node.isCompleted ? "x" : "")
            let due = node.dueDate.map { "@" + ISODay.string(from: $0) } ?? ""
            return "\(row.depth)\(box):\(node.text)\(due)"
        }
    }

    private func sample() -> (Outline, [UUID], [String]) {
        var outline = Outline()
        let a = outline.insert(text: #"Work & "play" <b> **bold** #tag"#)
        let t = outline.insert(text: "pay rent", kind: .task, parent: a)
        outline.setDueDate(ISODay.date(from: "2027-01-05"), for: t)
        let done = outline.insert(text: "done", kind: .task, parent: t)
        outline.toggleCompleted(done)
        outline.insert(text: "", parent: a)
        outline.insert(text: "", kind: .task, parent: a)
        outline.toggleCollapsed(a)
        let b = outline.insert(text: "# not a heading 日本 🎉")
        return (outline, [a, b], [
            #"0:Work & "play" <b> **bold** #tag"#, "1[ ]:pay rent@2027-01-05", "2[x]:done", "1:", "1[ ]:",
            "0:# not a heading 日本 🎉",
        ])
    }

    @Test(arguments: [OutlineExchange.Format.markdown, .opml])
    func readsBackWhatItWrites(format: OutlineExchange.Format) throws {
        let (outline, ids, expected) = sample()
        let data = OutlineExchange.data(for: ids, in: outline, as: format, title: "A & B")
        #expect(shape(try OutlineExchange.nodes(from: data, isOPML: format == .opml)) == expected)
    }

    @Test func exportsOnlyWhatIsAskedFor() {
        let (outline, ids, _) = sample()
        let data = OutlineExchange.data(for: [ids[1]], in: outline, as: .markdown, title: "")
        #expect(String(decoding: data, as: UTF8.self) == "- # not a heading 日本 🎉\n")
    }

    @Test func readsADocumentWithHeadings() {
        let text = """
            Intro
            # One
            Words
            - a
              1. b
            ### Deep
            - [x] c @2027-02-30
            ---
            ## Two
            Run:
            ```sh
            # a comment
              - indented
            ```
            # Last
            """
        #expect(shape(OutlineExchange.markdownNodes(from: text)) == [
            "0:Intro", "0:One", "1:Words", "1:a", "2:b", "1:Deep", "2[x]:c @2027-02-30",
            "1:Two", "2:Run:", "3:# a comment", "3:  - indented", "0:Last",
        ])
    }

    @Test func readsOPMLFromOtherApps() throws {
        let text = """
            <?xml version="1.0"?><opml version="2.0"><head><title>x</title></head><body>
            <outline text="Plan" _note="first&#10;second"><outline text="done" _complete="true"/>
            <outline text="omni" _status="unchecked"/></outline><outline title="feed"/></body></opml>
            """
        let nodes = try OutlineExchange.nodes(from: Data(text.utf8), isOPML: true)
        #expect(shape(nodes) == ["0:Plan", "1x:done", "1[ ]:omni", "0:feed"])
        #expect(nodes[0].note == "first\nsecond")
    }

    @Test func refusesWhatItCannotRead() {
        func problem(_ data: Data, opml: Bool) -> OutlineExchange.Problem? {
            do { _ = try OutlineExchange.nodes(from: data, isOPML: opml); return nil }
            catch { return error as? OutlineExchange.Problem }
        }
        #expect(problem(Data("<opml><body><outline".utf8), opml: true) == .unreadable)
        #expect(problem(Data("<html></html>".utf8), opml: true) == .unreadable)
        #expect(problem(Data("<opml><body/></opml>".utf8), opml: true) == .empty)
        #expect(problem(Data(" \n\n".utf8), opml: false) == .empty)
        #expect(problem(Data([0x89, 0x50, 0, 0, 0xFF]), opml: false) == .unreadable)
    }

    @Test func readsOtherEncodings() throws {
        for encoding in [String.Encoding.utf16, .windowsCP1252] {
            let data = try #require("- café".data(using: encoding))
            #expect(shape(try OutlineExchange.nodes(from: data, isOPML: false)) == ["0:café"])
        }
        #expect(shape(try OutlineExchange.nodes(from: Data("\u{FEFF}# T\r\n- a\r\n".utf8), isOPML: false)) == ["0:T", "1:a"])
    }
}
