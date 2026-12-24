import Foundation
import Testing
@testable import OutlineCore

private func texts(_ outline: Outline, root: UUID? = nil) -> [String] {
    outline.visibleRows(root: root).map { "\($0.depth):\(outline[$0.id]?.text ?? "?")" }
}

@Suite struct FractionalIndexTests {
    @Test func keysStayOrderedUnderRepeatedInsertion() {
        var keys = [FractionalIndex.key(between: nil, and: nil)]
        for _ in 0..<200 {
            keys.insert(FractionalIndex.key(between: nil, and: keys.first), at: 0)
            keys.append(FractionalIndex.key(between: keys.last, and: nil))
            keys.insert(FractionalIndex.key(between: keys[0], and: keys[1]), at: 1)
            let middle = keys.count / 2
            keys.insert(FractionalIndex.key(between: keys[middle - 1], and: keys[middle]), at: middle)
        }
        #expect(keys == keys.sorted())
        #expect(Set(keys).count == keys.count)
    }
}

@Suite struct OutlineTests {
    @Test func insertKeepsOrderAndDepth() {
        var outline = Outline()
        let a = outline.insert(text: "a")
        outline.insert(text: "c")
        outline.insert(text: "b", at: 1)
        outline.insert(text: "a1", parent: a)
        #expect(texts(outline) == ["0:a", "1:a1", "0:b", "0:c"])
    }

    @Test func rebuildingFromNodesKeepsTheTree() {
        var outline = Outline()
        let a = outline.insert(text: "a")
        outline.insert(text: "a2", parent: a)
        outline.insert(text: "a1", parent: a, at: 0)
        outline.insert(text: "b")
        let rebuilt = Outline(nodes: outline.allNodes.shuffled())
        #expect(texts(rebuilt) == texts(outline))
    }

    @Test func indentAndOutdent() {
        var outline = Outline()
        let a = outline.insert(text: "a")
        let b = outline.insert(text: "b")
        outline.insert(text: "c")

        let result1 = outline.indent(a)
        #expect(!result1)
        let result2 = outline.indent(b)
        #expect(result2)
        #expect(texts(outline) == ["0:a", "1:b", "0:c"])

        let result3 = outline.outdent(b)
        #expect(result3)
        #expect(texts(outline) == ["0:a", "0:b", "0:c"])
        let result4 = outline.outdent(b)
        #expect(!result4)
    }

    @Test func outdentStopsAtTheZoomRoot() {
        var outline = Outline()
        let a = outline.insert(text: "a")
        let child = outline.insert(text: "child", parent: a)
        let result5 = outline.outdent(child, root: a)
        #expect(!result5)
        #expect(outline[child]?.parentID == a)
    }

    @Test func indentExpandsTheNewParent() {
        var outline = Outline()
        let a = outline.insert(text: "a")
        outline.insert(text: "a1", parent: a)
        outline.toggleCollapsed(a)
        let b = outline.insert(text: "b")
        outline.indent(b)
        #expect(texts(outline) == ["0:a", "1:a1", "1:b"])
    }

    @Test func moveUpAndDown() {
        var outline = Outline()
        let a = outline.insert(text: "a")
        outline.insert(text: "b")
        outline.insert(text: "c")
        let result6 = outline.moveUp(a)
        #expect(!result6)
        let result7 = outline.moveDown(a)
        #expect(result7)
        #expect(texts(outline) == ["0:b", "0:a", "0:c"])
        let result8 = outline.moveDown(a)
        #expect(result8)
        let result9 = outline.moveDown(a)
        #expect(!result9)
        let result10 = outline.moveUp(a)
        #expect(result10)
        #expect(texts(outline) == ["0:b", "0:a", "0:c"])
    }

    @Test func moveRefusesCycles() {
        var outline = Outline()
        let a = outline.insert(text: "a")
        let child = outline.insert(text: "child", parent: a)
        let result11 = outline.move(a, toParent: child)
        #expect(!result11)
        let result12 = outline.move(a, toParent: a)
        #expect(!result12)
        #expect(texts(outline) == ["0:a", "1:child"])
    }

    @Test func splitInTheMiddle() {
        var outline = Outline()
        let a = outline.insert(text: "hello world")
        let focus = outline.split(a, atUTF16Offset: 5)
        #expect(focus != a)
        #expect(texts(outline) == ["0:hello", "0: world"])
    }

    @Test func splitAtStartOpensARowAbove() {
        var outline = Outline()
        let a = outline.insert(text: "hello")
        let focus = outline.split(a, atUTF16Offset: 0)
        #expect(focus == a)
        #expect(texts(outline) == ["0:", "0:hello"])
    }

    @Test func splitAtEndOfExpandedParentAddsFirstChild() {
        var outline = Outline()
        let a = outline.insert(text: "a")
        outline.insert(text: "a1", parent: a)
        let focus = outline.split(a, atUTF16Offset: 1)
        #expect(outline[focus]?.parentID == a)
        #expect(texts(outline) == ["0:a", "1:", "1:a1"])
    }

    @Test func mergeJoinsOntoTheRowAbove() {
        var outline = Outline()
        let a = outline.insert(text: "a")
        outline.insert(text: "a1", parent: a)
        let b = outline.insert(text: "b")
        let result = outline.mergeWithPrevious(b)
        #expect(result?.utf16Offset == 2)
        #expect(texts(outline) == ["0:a", "1:a1b"])
        let refused = outline.mergeWithPrevious(a)
        #expect(refused == nil)
    }

    @Test func deleteRemovesTheSubtree() {
        var outline = Outline()
        let a = outline.insert(text: "a")
        let child = outline.insert(text: "child", parent: a)
        outline.insert(text: "b")
        outline.delete(a)
        #expect(outline[child] == nil)
        #expect(texts(outline) == ["0:b"])
    }

    @Test func completionAndCollapse() {
        var outline = Outline()
        let a = outline.insert(text: "a")
        outline.insert(text: "a1", parent: a)
        outline.toggleCompleted(a)
        #expect(outline[a]?.isCompleted == true)
        outline.toggleCollapsed(a)
        #expect(texts(outline) == ["0:a"])
        #expect(texts(outline, root: a) == ["0:a1"])
    }
}

@Suite struct InlineMarkdownTests {
    @Test func findsStyles() {
        let spans = InlineMarkdown.spans(in: "**b** *i* `c` ~~s~~ [t](https://example.com)")
        #expect(spans.map(\.style) == [.bold, .italic, .code, .strikethrough, .link])
        #expect(spans[0].range == NSRange(location: 0, length: 5))
        #expect(spans[0].content == NSRange(location: 2, length: 1))
    }

    @Test func ignoresMarkersInsideCodeAndLooseAsterisks() {
        #expect(InlineMarkdown.spans(in: "`**x**`").map(\.style) == [.code])
        #expect(InlineMarkdown.spans(in: "2 * 3 * 4").isEmpty)
        #expect(InlineMarkdown.spans(in: "snake_case_name").isEmpty)
    }
}
