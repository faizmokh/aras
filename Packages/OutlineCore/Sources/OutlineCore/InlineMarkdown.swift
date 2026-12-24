import Foundation

/// Finds inline Markdown in a bullet's text. It reports ranges only, so each
/// platform's editor decides how to draw them.
public enum InlineMarkdown {
    public enum Style: Sendable {
        case bold
        case italic
        case code
        case strikethrough
        case link
    }

    public struct Span: Equatable, Sendable {
        public let style: Style
        /// The whole match, markers included, in UTF-16 units.
        public let range: NSRange
        /// The styled text between the markers.
        public let content: NSRange
    }

    private static let patterns: [(Style, NSRegularExpression)] = {
        let sources: [(Style, String)] = [
            (.code, #"`([^`\n]+)`"#),
            (.bold, #"\*\*(?=\S)(.+?)(?<=\S)\*\*"#),
            (.italic, #"(?<![\*\w])\*(?=[^\s\*])(.+?)(?<=[^\s\*])\*(?!\*)"#),
            (.italic, #"(?<!\w)_(?=\S)(.+?)(?<=\S)_(?!\w)"#),
            (.strikethrough, #"~~(?=\S)(.+?)(?<=\S)~~"#),
            (.link, #"\[([^\]\n]+)\]\([^)\s]+\)"#),
        ]
        return sources.compactMap { style, source in
            (try? NSRegularExpression(pattern: source)).map { (style, $0) }
        }
    }()

    public static func spans(in text: String) -> [Span] {
        let whole = NSRange(location: 0, length: text.utf16.count)
        var spans: [Span] = []
        var codeRanges: [NSRange] = []

        for (style, regex) in patterns {
            for match in regex.matches(in: text, range: whole) {
                // Markdown inside inline code is literal.
                if style != .code, codeRanges.contains(where: { NSIntersectionRange($0, match.range).length > 0 }) {
                    continue
                }
                if style == .code {
                    codeRanges.append(match.range)
                }
                spans.append(Span(style: style, range: match.range, content: match.range(at: 1)))
            }
        }
        return spans.sorted { $0.range.location < $1.range.location }
    }
}
