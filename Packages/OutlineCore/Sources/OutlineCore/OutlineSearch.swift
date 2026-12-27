import Foundation

/// A search over bullets, their notes included. Every word of the query must appear, in any
/// order, ignoring case and accents. A word that starts with `#` must be a
/// whole tag, so `#work` finds `#work` and `#work/client` but not `#workout`.
public struct OutlineSearch: Equatable, Sendable {
    public let terms: [String]
    /// The plain words, folded, as the bytes to look for in folded text.
    private let words: [[UInt8]]
    /// The tags asked for, as keys.
    private let tags: [WantedTag]

    private struct WantedTag: Equatable, Sendable {
        let key: String
        /// What the key of a tag nested under this one starts with.
        let prefix: String
    }

    public init(_ query: String = "") {
        terms = query.split(whereSeparator: \.isWhitespace).map(String.init)
        words = terms.filter { !Self.isTag($0) }.map { Array(Self.fold($0).utf8) }
        tags = terms.filter(Self.isTag).map {
            let key = OutlineTags.key(String($0.dropFirst()))
            return WantedTag(key: key, prefix: key + "/")
        }
    }

    public var isEmpty: Bool { terms.isEmpty }

    public func matches(_ text: String) -> Bool {
        guard !isEmpty else { return false }
        return matches(SearchableText(tags.isEmpty ? nil : text, folded: Self.fold(text)))
    }

    /// A note on one line, for showing under its row. If the search finds
    /// something in the note, the line starts shortly before it.
    public func preview(of note: String) -> String {
        // No row is wide enough for more, and a note can be very long.
        let limit = 400
        let lines = { (text: Substring) in
            text.split(whereSeparator: \.isNewline)
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
                .joined(separator: " ")
        }
        guard let first = ranges(in: note).first, let match = Range(first, in: note) else {
            return lines(note.drop(while: \.isWhitespace).prefix(limit))
        }
        var start = note.index(match.lowerBound, offsetBy: -24, limitedBy: note.startIndex) ?? note.startIndex
        if start > note.startIndex {
            // Begin with a whole word, unless the match is in the middle of a long one.
            start = note[start..<match.lowerBound].firstIndex(where: \.isWhitespace) ?? match.lowerBound
        }
        let isCut = note[..<start].contains { !$0.isWhitespace }
        return (isCut ? "…" : "") + lines(note[start...].prefix(limit))
    }

    /// The same test on text prepared ahead of time, which is what makes a
    /// search of the whole outline quick.
    func matches(_ text: SearchableText) -> Bool {
        guard !isEmpty else { return false }
        for wanted in tags {
            guard text.tags.contains(where: { $0.key == wanted.key || $0.key.hasPrefix(wanted.prefix) }) else {
                return false
            }
        }
        guard !words.isEmpty else { return true }
        let found = text.folded.utf8.withContiguousStorageIfAvailable { bytes -> Bool in
            words.allSatisfy { word in
                guard bytes.count >= word.count, let start = bytes.baseAddress else { return false }
                return word.withUnsafeBufferPointer { memmem(start, bytes.count, $0.baseAddress, $0.count) != nil }
            }
        }
        return found ?? words.allSatisfy { text.folded.contains(String(decoding: $0, as: UTF8.self)) }
    }

    /// Text with case and accents taken away, so that two spellings of a word
    /// are the same bytes.
    static func fold(_ text: String) -> String {
        if text.isASCII {
            return text.lowercased()
        }
        var folded = text.folding(options: options, locale: nil).precomposedStringWithCanonicalMapping
        folded.makeContiguousUTF8()
        return folded
    }

    private static func isTag(_ term: String) -> Bool {
        term.hasPrefix("#") && term.count > 1
    }

    /// Where the words occur in `text`, in UTF-16 units, for highlighting.
    public func ranges(in text: String) -> [NSRange] {
        let source = text as NSString
        var found: [NSRange] = []
        for term in terms {
            if Self.isTag(term) {
                found += OutlineTags.tags(in: text)
                    .filter { OutlineTags.tag($0.name, isUnder: String(term.dropFirst())) }
                    .map(\.range)
                continue
            }
            var start = 0
            while start < source.length {
                let range = source.range(
                    of: term,
                    options: Self.options,
                    range: NSRange(location: start, length: source.length - start)
                )
                guard range.location != NSNotFound, range.length > 0 else { break }
                found.append(range)
                start = NSMaxRange(range)
            }
        }
        return found.sorted { $0.location < $1.location }
    }

    private static let options: NSString.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
}

/// What a search reads of a row: its text and note folded once, and their tags.
struct SearchableText: Sendable {
    let folded: String
    let tags: [OutlineTags.IndexedTag]

    init(_ text: String, note: String) {
        // No word of a search has a line break in it, so none is found across the two.
        let whole = note.isEmpty ? text : text + "\n" + note
        self.init(whole, folded: OutlineSearch.fold(whole))
    }

    /// `text` is where the tags are read from. Pass `nil` to leave them out.
    init(_ text: String?, folded: String) {
        self.folded = folded
        tags = text.map(OutlineTags.indexedTags(in:)) ?? []
    }
}
