import Foundation

/// Turns pasted multi-line text into outline rows.
public enum OutlinePaste {
    public struct Item: Equatable, Sendable {
        public var text: String
        public var kind: OutlineNode.Kind
        public var isCompleted: Bool
        /// Nesting relative to the first line, which is always zero. A line is
        /// never more than one level deeper than the line before it.
        public var depth: Int
    }

    /// Reads one item per non-blank line. Indentation becomes depth, and list
    /// markers (`-`, `*`, `+`, `•`, `1.`) and task boxes (`[ ]`, `[x]`) are removed.
    public static func parse(_ text: String) -> [Item] {
        var items: [Item] = []
        /// Indent widths of the levels that are currently open.
        var indents: [Int] = []

        for line in text.split(whereSeparator: \.isNewline) {
            var width = 0
            var rest = line
            while let character = rest.first, character == " " || character == "\t" {
                width += character == "\t" ? 4 : 1
                rest.removeFirst()
            }
            guard !rest.allSatisfy(\.isWhitespace) else { continue }

            while let last = indents.last, last > width {
                indents.removeLast()
            }
            if indents.last != width {
                indents.append(width)
            }

            var item = content(of: rest)
            item.depth = indents.count - 1
            items.append(item)
        }
        return items
    }

    static func content(of line: Substring) -> Item {
        var text = line
        while text.last?.isWhitespace == true {
            text.removeLast()
        }
        if ["-", "*", "+", "•", "- [ ]", "- [x]", "- [X]"].contains(text) {
            // An empty item. The space after its marker was just trimmed.
            text += " "
        }

        if let marker = ["- ", "* ", "+ ", "• "].first(where: text.hasPrefix) {
            text.removeFirst(marker.count)
        } else {
            let digits = text.prefix(while: \.isNumber)
            let afterDigits = text.dropFirst(digits.count)
            if !digits.isEmpty, afterDigits.hasPrefix(". ") || afterDigits.hasPrefix(") ") {
                text = afterDigits.dropFirst(2)
            }
        }

        var kind = OutlineNode.Kind.bullet
        var isCompleted = false
        let boxes: [(String, Bool)] = [("[ ] ", false), ("[] ", false), ("[x] ", true), ("[X] ", true)]
        if let (box, done) = boxes.first(where: { text.hasPrefix($0.0) }) {
            text.removeFirst(box.count)
            kind = .task
            isCompleted = done
        }
        return Item(text: String(text), kind: kind, isCompleted: isCompleted, depth: 0)
    }
}

extension Outline {
    /// Pastes multi-line text at the selection in a row. The first line joins the
    /// row, the other lines become new rows after it, and the text that followed
    /// the selection moves to the end of the last new row.
    /// Returns where the caret should land, or `nil` if there was nothing to paste.
    public mutating func paste(
        _ text: String,
        into id: UUID,
        replacingUTF16Range range: Range<Int>
    ) -> (id: UUID, utf16Offset: Int)? {
        let items = OutlinePaste.parse(text)
        guard let node = self[id], let first = items.first else { return nil }

        let current = node.text
        let count = current.utf16.count
        let lower = min(max(range.lowerBound, 0), count)
        let upper = min(max(range.upperBound, lower), count)
        let head = String(current[..<String.Index(utf16Offset: lower, in: current)])
        let tail = String(current[String.Index(utf16Offset: upper, in: current)...])

        setText(head + first.text, for: id)
        if current.isEmpty {
            // An empty row becomes the first pasted line outright.
            setKind(first.kind, for: id)
            if first.isCompleted != node.isCompleted {
                toggleCompleted(id)
            }
        }

        /// The most recent row at each depth. New rows hang off these.
        var lastAtDepth = [id]
        for item in items.dropFirst() {
            let depth = min(item.depth, lastAtDepth.count)
            let newID: UUID
            if depth == 0 {
                let index = children(of: node.parentID).firstIndex { $0.id == lastAtDepth[0] }
                newID = insert(text: item.text, kind: item.kind, parent: node.parentID, at: index.map { $0 + 1 })
            } else {
                let parent = lastAtDepth[depth - 1]
                if self[parent]?.isCollapsed == true {
                    toggleCollapsed(parent)
                }
                newID = insert(text: item.text, kind: item.kind, parent: parent)
            }
            if item.isCompleted {
                toggleCompleted(newID)
            }
            lastAtDepth = Array(lastAtDepth.prefix(depth)) + [newID]
        }

        let lastID = lastAtDepth[lastAtDepth.count - 1]
        let lastText = self[lastID]?.text ?? ""
        if !tail.isEmpty {
            setText(lastText + tail, for: lastID)
        }
        return (lastID, lastText.utf16.count)
    }
}
