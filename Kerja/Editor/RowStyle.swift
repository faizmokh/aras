import AppKit
import OutlineCore

/// Fonts, metrics and live Markdown styling for a row's text.
@MainActor
enum RowStyle {
    static let font = NSFont.systemFont(ofSize: 14)
    /// Rows that group others are set a weight heavier, so depth reads at a glance.
    static let headingFont = NSFont.systemFont(ofSize: 14, weight: .semibold)
    static let metaFont = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)
    static let lineHeight = ceil(font.ascender - font.descender + font.leading)
    /// A one-line row is this tall, which sets the rhythm of the whole outline.
    static let rowHeight: CGFloat = 26
    static let topPadding = floor((rowHeight - lineHeight) / 2)
    static let bottomPadding = rowHeight - lineHeight - topPadding
    /// The outline stays this wide and centres itself in a wider window.
    static let columnWidth: CGFloat = 640

    static func baseAttributes(isCompleted: Bool, isHeading: Bool = false) -> [NSAttributedString.Key: Any] {
        [
            .font: isHeading ? headingFont : font,
            .foregroundColor: isCompleted ? NSColor.secondaryLabelColor : NSColor.labelColor,
            .strikethroughStyle: isCompleted ? NSUnderlineStyle.single.rawValue : 0,
        ]
    }

    /// Restyles the whole row. Rows are short, so this runs on every edit.
    /// The Markdown markers stay in the text and are dimmed.
    /// `highlights` are the ranges a search matched.
    static func apply(
        to storage: NSTextStorage,
        isCompleted: Bool,
        isHeading: Bool = false,
        highlights: [NSRange] = []
    ) {
        let whole = NSRange(location: 0, length: storage.length)
        storage.beginEditing()
        storage.setAttributes(baseAttributes(isCompleted: isCompleted, isHeading: isHeading), range: whole)

        for span in InlineMarkdown.spans(in: storage.string) {
            storage.addAttribute(.foregroundColor, value: NSColor.tertiaryLabelColor, range: span.range)
            storage.addAttribute(
                .foregroundColor,
                value: isCompleted ? NSColor.secondaryLabelColor : NSColor.labelColor,
                range: span.content
            )

            switch span.style {
            case .bold:
                addTrait(.boldFontMask, to: storage, in: span.content)
            case .italic:
                addTrait(.italicFontMask, to: storage, in: span.content)
            case .code:
                let codeFont = NSFont.monospacedSystemFont(ofSize: font.pointSize - 1, weight: .regular)
                storage.addAttribute(.font, value: codeFont, range: span.content)
            case .strikethrough:
                storage.addAttribute(.strikethroughStyle, value: NSUnderlineStyle.single.rawValue, range: span.content)
            case .tag:
                // The "#" is part of the tag, so it is tinted too. Clicking one filters by it.
                storage.addAttribute(.foregroundColor, value: NSColor.controlAccentColor, range: span.range)
                storage.addAttribute(.cursor, value: NSCursor.pointingHand, range: span.range)
            case .link:
                storage.addAttribute(.foregroundColor, value: NSColor.linkColor, range: span.content)
                storage.addAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue, range: span.content)
            }
        }
        for range in highlights where NSMaxRange(range) <= storage.length {
            storage.addAttribute(.backgroundColor, value: NSColor.systemYellow.withAlphaComponent(0.4), range: range)
        }
        storage.endEditing()
    }

    /// Adds a trait on top of whatever font is there, so bold and italic combine.
    private static func addTrait(_ trait: NSFontTraitMask, to storage: NSTextStorage, in range: NSRange) {
        var changes: [(NSFont, NSRange)] = []
        storage.enumerateAttribute(.font, in: range) { value, subrange, _ in
            let current = value as? NSFont ?? font
            changes.append((NSFontManager.shared.convert(current, toHaveTrait: trait), subrange))
        }
        for (converted, subrange) in changes {
            storage.addAttribute(.font, value: converted, range: subrange)
        }
    }
}
