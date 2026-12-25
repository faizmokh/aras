import Foundation

/// The file formats Kerja shares outlines in with other apps.
public enum OutlineExchange {
    public enum Format: Sendable {
        case markdown
        case opml
    }

    public enum Problem: Error, Equatable {
        /// The file is not text, or not OPML although it claims to be.
        case unreadable
        /// There is nothing in the file to import.
        case empty
    }

    /// Nodes `ids` and everything under them as a file.
    public static func data(for ids: [UUID], in outline: Outline, as format: Format, title: String) -> Data {
        switch format {
        case .markdown: Data((outline.markdown(of: ids, dueDates: true) + "\n").utf8)
        case .opml: Data(OPML.string(for: ids, in: outline, title: title).utf8)
        }
    }

    /// Reads a file into nodes, each parent before its children, ready for
    /// `Outline.insertCopies`. Anything that is not OPML is read as Markdown,
    /// which plain text is too.
    public static func nodes(from data: Data, isOPML: Bool) throws -> [OutlineNode] {
        let nodes: [OutlineNode]
        if isOPML {
            nodes = try OPML.nodes(from: data)
        } else {
            guard let text = text(from: data) else { throw Problem.unreadable }
            nodes = markdownNodes(from: text)
        }
        guard !nodes.isEmpty else { throw Problem.empty }
        return nodes
    }

    private static func text(from data: Data) -> String? {
        if let text = String(data: data, encoding: .utf8) {
            // A file with null bytes is not text, whatever it decodes as.
            guard !text.contains("\0") else { return utf16(data) }
            return text.hasPrefix("\u{FEFF}") ? String(text.dropFirst()) : text
        }
        return utf16(data) ?? (data.contains(0) ? nil : String(data: data, encoding: .windowsCP1252))
    }

    /// UTF-16 is only taken at its word if the file starts with its mark.
    private static func utf16(_ data: Data) -> String? {
        guard data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]) else { return nil }
        return String(data: data, encoding: .utf16)
    }

    // MARK: Markdown

    /// Reads Markdown as rows. Lists nest by their indent, and what follows a
    /// heading goes under it. Lines of a code block go under the line before it.
    static func markdownNodes(from text: String) -> [OutlineNode] {
        var builder = TreeBuilder()
        /// The levels of the headings that are open, and the list indents.
        var headings: [Int] = []
        var indents: [Int] = []
        var fence: String?
        var fenceDepth = 0

        for line in text.split(whereSeparator: \.isNewline) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { continue }

            if let open = fence {
                if trimmed.hasPrefix(open), trimmed.allSatisfy({ $0 == open.first }) {
                    fence = nil
                } else {
                    builder.add(OutlineNode(text: String(line)), depth: fenceDepth)
                }
                continue
            }
            if let mark = ["```", "~~~"].first(where: trimmed.hasPrefix) {
                fence = mark
                fenceDepth = builder.depth + 1
                continue
            }

            let level = line.prefix { $0 == "#" }.count
            if (1...6).contains(level), line.dropFirst(level).first == " " {
                while let last = headings.last, last >= level {
                    headings.removeLast()
                }
                let title = trimmed.dropFirst(level).trimmingCharacters(in: .whitespaces)
                builder.add(OutlineNode(text: title), depth: headings.count)
                headings.append(level)
                indents = []
                continue
            }
            if trimmed.count >= 3, let mark = trimmed.first, "-*_".contains(mark), trimmed.allSatisfy({ $0 == mark }) {
                // A rule across the page.
                continue
            }

            let space = line.prefix { $0 == " " || $0 == "\t" }
            let width = space.reduce(0) { $0 + ($1 == "\t" ? 4 : 1) }
            while let last = indents.last, last > width {
                indents.removeLast()
            }
            if indents.last != width {
                indents.append(width)
            }
            let item = OutlinePaste.content(of: line.dropFirst(space.count))
            var node = OutlineNode(text: item.text, kind: item.kind)
            if item.isCompleted {
                node.completedAt = Date()
            }
            if item.kind == .task {
                takeDueDate(from: &node)
            }
            builder.add(node, depth: headings.count + indents.count - 1)
        }
        return builder.nodes
    }

    /// Takes a date such as `@2027-01-05` off the end of a task.
    private static func takeDueDate(from node: inout OutlineNode) {
        let word = node.text.split(separator: " ").last ?? ""
        guard word.hasPrefix("@"), let due = ISODay.date(from: String(word.dropFirst())) else { return }
        node.dueDate = due
        node.text = String(node.text.dropLast(word.count)).trimmingCharacters(in: .whitespaces)
    }
}

/// Collects nodes in reading order, hanging each from the last one above it.
struct TreeBuilder {
    private(set) var nodes: [OutlineNode] = []
    private var open: [UUID] = []

    /// The depth of the last node, or -1 before the first.
    var depth: Int { open.count - 1 }

    mutating func add(_ node: OutlineNode, depth: Int) {
        var node = node
        open = Array(open.prefix(max(depth, 0)))
        node.parentID = open.last
        nodes.append(node)
        open.append(node.id)
    }
}

/// Days as `2027-01-05`, in the Gregorian calendar whatever the user's own is.
enum ISODay {
    private static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        return calendar
    }

    static func string(from date: Date) -> String {
        let day = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", day.year ?? 0, day.month ?? 0, day.day ?? 0)
    }

    static func date(from text: String) -> Date? {
        guard text.wholeMatch(of: /\d{4}-\d{2}-\d{2}/) != nil,
              case .date(let date) = DueToken.value(of: text, calendar: calendar) else { return nil }
        return date
    }
}

/// OPML, the outline format most outliners read. Tasks and due dates have no
/// place in the standard, so they go in attributes of their own, which other
/// apps pass over. `_complete` and `_note` are the names other outliners use.
enum OPML {
    static func string(for ids: [UUID], in outline: Outline, title: String) -> String {
        var out = """
            <?xml version="1.0" encoding="UTF-8"?>
            <opml version="2.0">
              <head>
                <title>\(escape(title))</title>
              </head>
              <body>

            """
        func add(_ node: OutlineNode, indent: String) {
            out += "\(indent)<outline text=\"\(escape(node.text))\""
            if node.kind == .task { out += " _task=\"true\"" }
            if node.isCompleted { out += " _complete=\"true\"" }
            if let due = node.dueDate { out += " _due=\"\(ISODay.string(from: due))\"" }
            if !node.note.isEmpty { out += " _note=\"\(escape(node.note))\"" }
            let children = outline.children(of: node.id)
            if children.isEmpty {
                out += "/>\n"
            } else {
                out += ">\n"
                for child in children {
                    add(child, indent: indent + "  ")
                }
                out += "\(indent)</outline>\n"
            }
        }
        for id in ids {
            if let node = outline[id] {
                add(node, indent: "    ")
            }
        }
        return out + "  </body>\n</opml>\n"
    }

    private static func escape(_ text: String) -> String {
        var out = ""
        for scalar in text.unicodeScalars {
            switch scalar {
            case "&": out += "&amp;"
            case "<": out += "&lt;"
            case ">": out += "&gt;"
            case "\"": out += "&quot;"
            case "\n": out += "&#10;"
            case "\r": out += "&#13;"
            case "\t": out += "&#9;"
            case "\u{0}"..."\u{1F}", "\u{FFFE}", "\u{FFFF}": break // Not allowed in XML at all.
            default: out.unicodeScalars.append(scalar)
            }
        }
        return out
    }

    static func nodes(from data: Data) throws -> [OutlineNode] {
        let reader = Reader()
        let parser = XMLParser(data: data)
        parser.delegate = reader
        guard parser.parse(), reader.isOPML else { throw OutlineExchange.Problem.unreadable }
        return reader.builder.nodes
    }

    private final class Reader: NSObject, XMLParserDelegate {
        var builder = TreeBuilder()
        var isOPML = false
        private var depth = 0

        func parser(
            _ parser: XMLParser,
            didStartElement name: String,
            namespaceURI: String?,
            qualifiedName: String?,
            attributes: [String: String]
        ) {
            switch name.lowercased() {
            case "opml":
                isOPML = true
            case "outline":
                add(attributes)
                depth += 1
            default:
                break
            }
        }

        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
            if name.lowercased() == "outline" {
                depth -= 1
            }
        }

        private func add(_ attributes: [String: String]) {
            let text = attributes["text"] ?? attributes["title"] ?? ""
            // OmniOutliner writes a checkbox as its status.
            let status = attributes["_status"]
            let isDone = attributes["_complete"] == "true" || status == "checked"
            let isTask = attributes["_task"] == "true" || status != nil
            builder.add(
                OutlineNode(
                    text: text.split(whereSeparator: \.isNewline).joined(separator: " "),
                    kind: isTask ? .task : .bullet,
                    completedAt: isDone ? Date() : nil,
                    dueDate: attributes["_due"].flatMap(ISODay.date)
                ),
                depth: depth
            )
            // Kerja does not show notes yet, so they come in as rows where
            // they can be seen.
            for line in (attributes["_note"] ?? "").split(whereSeparator: \.isNewline)
            where !line.allSatisfy(\.isWhitespace) {
                builder.add(OutlineNode(text: String(line)), depth: depth + 1)
            }
        }
    }
}
