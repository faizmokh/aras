import Foundation

/// Finds inline Markdown in a bullet's text. It reports ranges only, so each
/// platform's editor decides how to draw them.
public enum InlineMarkdown {
    public enum Style: Sendable {
        case bold
        case italic
        case code
        case strikethrough
        /// `[title](address)`, or an address on its own, which has no markers.
        case link
        /// `#tag`. The content is the name without the `#`.
        case tag
    }

    public struct Span: Equatable, Sendable {
        public let style: Style
        /// The whole match, markers included, in UTF-16 units.
        public let range: NSRange
        /// The styled text between the markers.
        public let content: NSRange
        /// Where a link leads. Nil for other styles, and for a link whose
        /// address cannot be opened.
        public var url: URL?
    }

    private static let patterns: [(Style, NSRegularExpression)] = {
        let sources: [(Style, String)] = [
            (.code, #"`([^`\n]+)`"#),
            // The address may have pairs of parentheses in it.
            (.link, #"\[([^\]\n]+)\]\(((?:[^()\s]|\([^()\s]*\))+)\)"#),
            (.bold, #"\*\*(?=\S)(.+?)(?<=\S)\*\*"#),
            (.italic, #"(?<![\*\w])\*(?=[^\s\*])(.+?)(?<=[^\s\*])\*(?!\*)"#),
            (.italic, #"(?<!\w)_(?=\S)(.+?)(?<=\S)_(?!\w)"#),
            (.strikethrough, #"~~(?=\S)(.+?)(?<=\S)~~"#),
            // A tag needs a letter, so "#1" stays a number. It runs last, after
            // the code and link ranges are known.
            (.tag, #"(?<![\w#&/])#((?=[\w\-/]*\p{L})\w[\w\-/]*)"#),
        ]
        return sources.compactMap { style, source in
            (try? NSRegularExpression(pattern: source)).map { (style, $0) }
        }
    }()

    public static func spans(in text: String) -> [Span] {
        spans(in: text, lookingFor: nil)
    }

    /// The text without its Markdown markers, on one line. Tags keep their `#`.
    public static func plainText(_ text: String) -> String {
        var markers = IndexSet()
        for span in spans(in: text) where span.style != .tag {
            guard let whole = Range(span.range), let content = Range(span.content) else { continue }
            var around = IndexSet(integersIn: whole)
            around.subtract(IndexSet(integersIn: content))
            markers.formUnion(around)
        }
        let plain = NSMutableString(string: text)
        // From the end, so the places still to go do not move.
        for marker in markers.rangeView.reversed() {
            plain.deleteCharacters(in: NSRange(marker))
        }
        return (plain as String).split(whereSeparator: \.isNewline).joined(separator: " ")
    }

    /// The tags alone. Only code and links can hide a tag, so the other
    /// styles are not looked for.
    static func tagSpans(in text: String) -> [Span] {
        spans(in: text, lookingFor: [.code, .link, .tag]).filter { $0.style == .tag }
    }

    private static func spans(in text: String, lookingFor wanted: Set<Style>?) -> [Span] {
        let whole = NSRange(location: 0, length: text.utf16.count)
        var spans: [Span] = []
        var codeRanges: [NSRange] = []
        var linkRanges: [NSRange] = []
        var addressRanges: [NSRange] = []
        func overlaps(_ range: NSRange, _ others: [NSRange]) -> Bool {
            others.contains { NSIntersectionRange($0, range).length > 0 }
        }
        /// Addresses on their own. They are looked for once code and written
        /// out links are known, since those can have an address in them.
        func addBareLinks() {
            for (range, url) in OutlineLinks.addresses(in: text) where !overlaps(range, codeRanges + linkRanges) {
                linkRanges.append(range)
                addressRanges.append(range)
                spans.append(Span(style: .link, range: range, content: range, url: url))
            }
        }

        for (style, regex) in patterns where wanted?.contains(style) != false {
            for match in regex.matches(in: text, range: whole) {
                // Markdown inside inline code is literal.
                if style != .code, overlaps(match.range, codeRanges) {
                    continue
                }
                // A "#" inside a link is part of its address or title.
                if style == .tag, overlaps(match.range, linkRanges) {
                    continue
                }
                let content = match.range(at: 1)
                // Nor does a "_" or "*" in an address style anything.
                let end = NSMaxRange(content)
                let markers = [
                    NSRange(location: match.range.location, length: content.location - match.range.location),
                    NSRange(location: end, length: NSMaxRange(match.range) - end),
                ]
                if style != .code, style != .link, markers.contains(where: { overlaps($0, addressRanges) }) {
                    continue
                }
                var url: URL?
                if style == .code {
                    codeRanges.append(match.range)
                } else if style == .link {
                    linkRanges.append(match.range)
                    addressRanges.append(match.range(at: 2))
                    url = OutlineLinks.url(for: (text as NSString).substring(with: match.range(at: 2)))
                }
                spans.append(Span(style: style, range: match.range, content: content, url: url))
            }
            if style == .link {
                addBareLinks()
            }
        }
        return spans.sorted { $0.range.location < $1.range.location }
    }
}
