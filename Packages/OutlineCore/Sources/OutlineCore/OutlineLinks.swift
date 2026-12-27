import Foundation

/// Web and email addresses in a bullet's text.
public enum OutlineLinks {
    /// `https://…`, `www.…` and `name@example.com`. A bare `example.com` is
    /// left alone, since file names such as `notes.md` look the same.
    private static let pattern = try? NSRegularExpression(
        pattern: #"(?<![A-Z0-9])https?://[^\s<>"`]+"#
            + #"|(?<![A-Z0-9/.@\-])www\.[A-Z0-9\-]+\.[^\s<>"`]+"#
            + #"|(?<![A-Z0-9.+%/@\-])(?:mailto:)?[A-Z0-9][\w.+%\-]*@(?:[A-Z0-9\-]+\.)+[A-Z]{2,}(?![A-Z0-9@])"#,
        options: .caseInsensitive
    )

    /// The addresses written out in `text`, with their places in UTF-16 units.
    static func addresses(in text: String) -> [(range: NSRange, url: URL)] {
        // Every link has one of these, and most rows have neither.
        guard text.hasByte(UInt8(ascii: "@")) || text.hasByte(UInt8(ascii: ".")) || text.hasByte(UInt8(ascii: "/")),
              let pattern else { return [] }
        let source = text as NSString
        return pattern.matches(in: text, range: NSRange(location: 0, length: source.length)).compactMap { match in
            let before = match.range.location > 0
                ? source.substring(with: NSRange(location: match.range.location - 1, length: 1)) : ""
            let address = trimmed(source.substring(with: match.range), after: before)
            return url(for: address).map {
                (NSRange(location: match.range.location, length: address.utf16.count), $0)
            }
        }
    }

    /// Without the punctuation of the sentence around the address, or the
    /// Markdown markers it stands between.
    private static func trimmed(_ address: String, after before: String) -> String {
        var address = Substring(address)
        while let last = address.last {
            switch last {
            case ".", ",", ";", ":", "!", "?", "'", "’", "”", "»", "。", "，", "、", "*", "~":
                break
            case "_":
                guard before == "_" else { return String(address) }
            case ")", "]", "}":
                // A closing bracket belongs to the address if it opens there too.
                let open: Character = last == ")" ? "(" : last == "]" ? "[" : "{"
                guard address.count(where: { $0 == last }) > address.count(where: { $0 == open }) else {
                    return String(address)
                }
            default:
                return String(address)
            }
            address.removeLast()
        }
        return String(address)
    }

    /// What an address opens. An app's own scheme works too, but a link never
    /// opens a file or runs a script.
    static func url(for address: String) -> URL? {
        if address.range(of: #"^[A-Za-z][A-Za-z0-9+.\-]*:(?!\d)"#, options: .regularExpression) != nil {
            guard let url = URL(string: address), let scheme = url.scheme?.lowercased(),
                  !["file", "javascript", "data"].contains(scheme) else { return nil }
            if scheme == "http" || scheme == "https" {
                return url.host()?.isEmpty == false ? url : nil
            }
            return url
        }
        if address.range(of: #"^[^\s/@:]+@[^\s/@:]+\.[^\s/@:]+$"#, options: .regularExpression) != nil {
            return URL(string: "mailto:" + address)
        }
        // "example.com/page", but not "#part" or "/page".
        guard address.range(of: #"^[\p{L}\p{N}][\p{L}\p{N}\-]*(\.[\p{L}\p{N}\-]+)+([:/?#]|$)"#, options: .regularExpression) != nil else {
            return nil
        }
        return URL(string: "https://" + address)
    }

    /// `text` with the part at `range` made a link to `address`, as the
    /// Markdown to put in its place. Nil if `address` is not exactly one
    /// address, or if that part cannot be a link's title.
    public static func link(to address: String, titled range: NSRange, in text: String) -> String? {
        let address = address.trimmingCharacters(in: .whitespacesAndNewlines)
        let whole = NSRange(location: 0, length: address.utf16.count)
        guard range.length > 0, NSMaxRange(range) <= text.utf16.count,
              addresses(in: address).map(\.range) == [whole] else { return nil }
        let title = (text as NSString).substring(with: range)
        guard !title.trimmingCharacters(in: .whitespaces).isEmpty,
              !title.contains(where: { $0.isNewline || $0 == "[" || $0 == "]" }),
              !InlineMarkdown.spans(in: text).contains(where: {
                  ($0.style == .link || $0.style == .code) && NSIntersectionRange($0.range, range).length > 0
              }) else { return nil }
        let link = "[\(title)](\(address))"
        if InlineMarkdown.spans(in: link).contains(where: { $0.style == .link && $0.range.length == link.utf16.count }) {
            return link
        }
        // Its parentheses do not pair up, so they would end the link early.
        return "[\(title)](\(address.replacing("(", with: "%28").replacing(")", with: "%29")))"
    }
}
