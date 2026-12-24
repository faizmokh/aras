import AppKit
import OutlineCore

/// Fonts, metrics and live Markdown styling for a row's text.
@MainActor
enum RowStyle {
    static let font = NSFont.systemFont(ofSize: 15)
    static let lineHeight = ceil(font.ascender - font.descender + font.leading)
    static let verticalPadding: CGFloat = 4

    static func baseAttributes(isCompleted: Bool) -> [NSAttributedString.Key: Any] {
        [
            .font: font,
            .foregroundColor: isCompleted ? NSColor.secondaryLabelColor : NSColor.labelColor,
            .strikethroughStyle: isCompleted ? NSUnderlineStyle.single.rawValue : 0,
        ]
    }

    /// Restyles the whole row. Rows are short, so this runs on every edit.
    /// The Markdown markers stay in the text and are dimmed.
    static func apply(to storage: NSTextStorage, isCompleted: Bool) {
        let whole = NSRange(location: 0, length: storage.length)
        storage.beginEditing()
        storage.setAttributes(baseAttributes(isCompleted: isCompleted), range: whole)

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
            case .link:
                storage.addAttribute(.foregroundColor, value: NSColor.linkColor, range: span.content)
                storage.addAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue, range: span.content)
            }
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
