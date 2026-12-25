import Foundation

/// Tags written into a bullet's text as `#work` or `#work/client`.
public enum OutlineTags {
    public struct Tag: Equatable, Sendable {
        /// The tag without its `#`, as typed.
        public let name: String
        /// The whole tag, `#` included, in UTF-16 units.
        public let range: NSRange
    }

    public static func tags(in text: String) -> [Tag] {
        guard text.hasByte(UInt8(ascii: "#")) else { return [] }
        let source = text as NSString
        return InlineMarkdown.tagSpans(in: text)
            .map { Tag(name: source.substring(with: $0.content), range: $0.range) }
    }

    /// A tag as the outline remembers it for each row: its name as typed and
    /// the key that other spellings share.
    struct IndexedTag: Equatable, Sendable {
        let name: String
        let key: String
    }

    /// The tags of a row, each once, in the order they are written.
    static func indexedTags(in text: String) -> [IndexedTag] {
        guard text.hasByte(UInt8(ascii: "#")) else { return [] }
        var found: [IndexedTag] = []
        for tag in tags(in: text) {
            let key = key(tag.name)
            if !found.contains(where: { $0.key == key }) {
                found.append(IndexedTag(name: tag.name, key: key))
            }
        }
        return found
    }

    /// The form two spellings of one tag share: `#Café` and `#cafe` are the same tag.
    public static func key(_ name: String) -> String {
        name.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }

    /// The tags in `names` that finish what has been typed after a `#`, in
    /// the order given. A tag that is already typed in full is left out.
    public static func completions(for partial: String, among names: [String], limit: Int = 12) -> [String] {
        let typed = key(partial)
        var seen: Set<String> = []
        var result: [String] = []
        for name in names {
            let candidate = key(name)
            guard candidate.hasPrefix(typed), candidate != typed, seen.insert(candidate).inserted else { continue }
            result.append(name)
            if result.count == limit { break }
        }
        return result
    }

    /// Whether a tag is `wanted` itself or nested under it, as `work/client` is under `work`.
    public static func tag(_ name: String, isUnder wanted: String) -> Bool {
        let name = key(name)
        let wanted = key(wanted)
        return name == wanted || name.hasPrefix(wanted + "/")
    }
}

extension Outline {
    /// Every tag used under `root` with the number of rows that carry it,
    /// most used first. A tag is spelled the way it was first met.
    public func tagCounts(root: UUID? = nil) -> [(name: String, count: Int)] {
        var names: [String: String] = [:]
        var counts: [String: Int] = [:]
        forEachTaggedRow(under: root) { tags in
            for tag in tags {
                counts[tag.key, default: 0] += 1
                if names[tag.key] == nil {
                    names[tag.key] = tag.name
                }
            }
        }
        return counts
            .sorted { ($1.value, $0.key) < ($0.value, $1.key) }
            .map { (names[$0.key] ?? $0.key, $0.value) }
    }
}

extension String {
    /// Whether the UTF-8 form of the text has `byte` in it. Every row is
    /// asked this as the outline loads, so the bytes are searched in place.
    func hasByte(_ byte: UInt8) -> Bool {
        utf8.withContiguousStorageIfAvailable { bytes in
            bytes.isEmpty ? false : memchr(bytes.baseAddress, Int32(byte), bytes.count) != nil
        } ?? utf8.contains(byte)
    }

    var isASCII: Bool {
        utf8.withContiguousStorageIfAvailable { $0.allSatisfy { $0 < 0x80 } } ?? utf8.allSatisfy { $0 < 0x80 }
    }
}
