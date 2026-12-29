import AppKit
import OutlineCore

/// Fonts, metrics and live Markdown styling for a row's text.
@MainActor
enum RowStyle {
    /// The sizes that follow from Settings, worked out once for each change there.
    private struct Metrics {
        let font: NSFont
        let metaFont: NSFont
        let noteFont: NSFont
        let parentFont: NSFont
        let headingFont: NSFont
        let plainHeadingFont: NSFont
        let lineHeight: CGFloat
        let noteLineHeight: CGFloat
        let rowHeight: CGFloat
        let groupGap: CGFloat
        let columnWidth: CGFloat
        let completed: AppSettings.CompletedTasks

        @MainActor init(_ settings: AppSettings) {
            let size = CGFloat(settings.textSize)
            func make(_ size: CGFloat, _ weight: NSFont.Weight = .regular) -> NSFont {
                let system = NSFont.systemFont(ofSize: size, weight: weight)
                let design: NSFontDescriptor.SystemDesign
                switch settings.typeface {
                case .system: return system
                case .serif: design = .serif
                case .mono: design = .monospaced
                case .family(let name):
                    // The font manager counts weights its own way, and gives the nearest the family has.
                    let managerWeight = weight == .semibold ? 8 : weight == .medium ? 6 : 5
                    // A family that is no longer installed falls back to the system's.
                    return NSFontManager.shared.font(withFamily: name, traits: [], weight: managerWeight, size: size) ?? system
                }
                return system.fontDescriptor.withDesign(design).flatMap { NSFont(descriptor: $0, size: size) } ?? system
            }
            /// Room for the tallest of the fonts, since some families need more than the usual line.
            func height(_ usual: CGFloat, for fonts: NSFont...) -> CGFloat {
                max(usual.rounded(), fonts.map { ($0.ascender - $0.descender + $0.leading).rounded(.up) }.max() ?? 0)
            }
            font = make(size)
            metaFont = NSFont.monospacedDigitSystemFont(ofSize: size - 2.5, weight: .regular)
            noteFont = make(size - 1.5)
            parentFont = make(size, .medium)
            headingFont = make(size + 1, .semibold)
            plainHeadingFont = make(size + 1)
            // 20 for text of 14, and 17 for a note of 12.5.
            lineHeight = height(size * 10 / 7, for: font, parentFont, headingFont, plainHeadingFont)
            noteLineHeight = height((size - 1.5) * 1.36, for: noteFont)
            let isCompact = settings.rowSpacing == .compact
            rowHeight = lineHeight + (isCompact ? 4 : 8)
            groupGap = isCompact ? 10 : 16
            columnWidth = settings.columnWidth.points
            completed = settings.completedTasks
        }
    }

    private static var cachedMetrics: Metrics?
    private static var metrics: Metrics {
        if let cachedMetrics { return cachedMetrics }
        let metrics = Metrics(AppSettings.shared)
        cachedMetrics = metrics
        return metrics
    }

    /// Called when a choice in Settings changes any of the sizes or fonts here.
    static func settingsChanged() {
        cachedMetrics = nil
    }

    static var font: NSFont { metrics.font }
    static var metaFont: NSFont { metrics.metaFont }
    /// For a note under its row. On the zoomed page a note is as large as the rows.
    static var noteFont: NSFont { metrics.noteFont }
    /// The lines of a row are this far apart, so a row that wraps keeps the
    /// rhythm of the list.
    static var lineHeight: CGFloat { metrics.lineHeight }
    static var noteLineHeight: CGFloat { metrics.noteLineHeight }
    static var pageNoteLineHeight: CGFloat { metrics.lineHeight + 1 }
    /// A one-line row is this tall, which sets the rhythm of the whole outline.
    static var rowHeight: CGFloat { metrics.rowHeight }
    static var topPadding: CGFloat { floor((rowHeight - lineHeight) / 2) }
    static var bottomPadding: CGFloat { rowHeight - lineHeight - topPadding }
    /// The room above a top-level row that groups others, and above the row
    /// after its group, which sets the groups apart.
    static var groupGap: CGFloat { metrics.groupGap }
    /// The outline stays this wide and centres itself in a wider window.
    static var columnWidth: CGFloat { metrics.columnWidth }

    /// How much a row stands out for the rows it groups, so depth reads at a glance.
    enum Emphasis {
        case none
        /// A row somewhere in the outline that groups others.
        case parent
        /// A top-level row that groups others.
        case heading
        /// A heading with bold words in it, which would not stand out in a row that is heavy all over.
        case plainHeading

        @MainActor var font: NSFont {
            switch self {
            case .none: RowStyle.font
            case .parent: RowStyle.parentFont
            case .heading: RowStyle.headingFont
            case .plainHeading: RowStyle.plainHeadingFont
            }
        }
    }

    private static var parentFont: NSFont { metrics.parentFont }
    private static var headingFont: NSFont { metrics.headingFont }
    private static var plainHeadingFont: NSFont { metrics.plainHeadingFont }

    // MARK: Colours

    /// Notes, dates and counts. `secondaryLabelColor` is too faint for text this small.
    static let secondaryText = ink(light: 0.66, dark: 0.66)
    /// Text that waits for the pointer, such as the path over a task in Today.
    /// Marks text a search matched.
    static let searchMatch = NSAttributedString.Key("ArasSearchMatch")
    static let matchFill = NSColor.systemYellow.withAlphaComponent(0.4)
    /// A disclosure arrow at rest. It reaches `glyph` with the pointer on its row.
    static let restingChevron = ink(light: 0.3, dark: 0.3)
    static let faintText = ink(light: 0.5, dark: 0.5)
    /// A row a filter shows only because a row under it matched.
    static let contextText = ink(light: 0.55, dark: 0.55)
    /// The bullet of such a row.
    static let contextGlyph = ink(light: 0.28, dark: 0.3)
    /// A task that is done.
    static let completedText = ink(light: 0.55, dark: 0.5)
    /// Bullets, empty checkboxes and disclosure arrows.
    static let glyph = ink(light: 0.45, dark: 0.45)
    /// The indent guides, which only have to be findable.
    static let guide = ink(light: 0.07, dark: 0.08)
    /// Behind a count or a date that is not pressing.
    static let chip = ink(light: 0.06, dark: 0.1)
    /// The part of a progress ring still to do.
    static let track = ink(light: 0.13, dark: 0.18)
    /// Small text in the accent colour, which alone is too light on a white page.
    static let accentText = NSColor(name: nil) { appearance in
        let accent = NSColor.controlAccentColor
        return accent.blended(withFraction: 0.25, of: isDark(appearance) ? .white : .black) ?? accent
    }
    /// A date that is due. `systemOrange` cannot be read on a white page.
    static let urgentText = NSColor(name: nil) { appearance in
        isDark(appearance) ? .systemOrange : NSColor(srgbRed: 0.72, green: 0.31, blue: 0, alpha: 1)
    }

    private nonisolated static func isDark(_ appearance: NSAppearance) -> Bool {
        let dark: [NSAppearance.Name] = [.darkAqua, .accessibilityHighContrastDarkAqua]
        return appearance.bestMatch(from: [.aqua, .accessibilityHighContrastAqua] + dark).map(dark.contains) ?? false
    }

    /// Black on a light page and white on a dark one, stronger when more contrast is asked for.
    private nonisolated static func ink(light: CGFloat, dark: CGFloat) -> NSColor {
        NSColor(name: nil) { appearance in
            let isDark = isDark(appearance)
            let isHighContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
            let alpha = (isDark ? dark : light) + (isHighContrast ? 0.2 : 0)
            return NSColor(white: isDark ? 1 : 0, alpha: min(alpha, 1))
        }
    }

    // MARK: Text

    /// Lines `lineHeight` apart with the text in the middle of each. Left to
    /// itself, TextKit puts all the extra room above the text.
    static func lineAttributes(font: NSFont, lineHeight: CGFloat) -> [NSAttributedString.Key: Any] {
        let natural = font.ascender - font.descender + font.leading
        return [.paragraphStyle: paragraphStyle(lineHeight: lineHeight), .baselineOffset: (lineHeight - natural) / 2]
    }

    static func paragraphStyle(lineHeight: CGFloat) -> NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.minimumLineHeight = lineHeight
        style.maximumLineHeight = lineHeight
        return style
    }

    static func baseAttributes(
        isCompleted: Bool,
        emphasis: Emphasis = .none,
        isDimmed: Bool = false
    ) -> [NSAttributedString.Key: Any] {
        var attributes = lineAttributes(font: emphasis.font, lineHeight: lineHeight)
        attributes[.font] = emphasis.font
        attributes[.foregroundColor] = textColor(isCompleted: isCompleted, isDimmed: isDimmed)
        // Settings can leave a finished task looking like any other row. Its tick says it is done.
        let strikes = isCompleted && metrics.completed != .show
        attributes[.strikethroughStyle] = strikes ? NSUnderlineStyle.single.rawValue : 0
        if emphasis == .heading {
            attributes[.kern] = -0.1
        }
        return attributes
    }

    /// `isDimmed` is for a row that is only there to show where a match is.
    private static func textColor(isCompleted: Bool, isDimmed: Bool) -> NSColor {
        isCompleted && metrics.completed != .show ? completedText : isDimmed ? contextText : .labelColor
    }

    static func noteAttributes(
        font: NSFont = noteFont,
        lineHeight: CGFloat = noteLineHeight,
        color: NSColor = .labelColor
    ) -> [NSAttributedString.Key: Any] {
        var attributes = lineAttributes(font: font, lineHeight: lineHeight)
        attributes[.font] = font
        attributes[.foregroundColor] = color
        return attributes
    }

    /// Restyles the whole row. Rows are short, so this runs on every edit.
    /// The Markdown markers stay in the text. They are dimmed if `showsMarkers`,
    /// which is for the row being edited, and take up no room otherwise.
    /// `highlights` are the ranges a search matched.
    static func apply(
        to storage: NSTextStorage,
        isCompleted: Bool,
        emphasis: Emphasis = .none,
        isDimmed: Bool = false,
        showsMarkers: Bool = false,
        highlights: [NSRange] = []
    ) {
        let whole = NSRange(location: 0, length: storage.length)
        storage.beginEditing()
        storage.setAttributes(
            baseAttributes(isCompleted: isCompleted, emphasis: emphasis, isDimmed: isDimmed), range: whole
        )
        applyMarkdown(
            to: storage,
            color: textColor(isCompleted: isCompleted, isDimmed: isDimmed),
            showsMarkers: showsMarkers,
            highlights: highlights
        )
        storage.endEditing()
    }

    /// Styles a note, which has the same Markdown and tags as a row.
    static func applyNote(
        to text: NSMutableAttributedString,
        font: NSFont = noteFont,
        lineHeight: CGFloat = noteLineHeight,
        color: NSColor = .labelColor,
        showsMarkers: Bool = false,
        highlights: [NSRange] = []
    ) {
        text.beginEditing()
        text.setAttributes(
            noteAttributes(font: font, lineHeight: lineHeight, color: color),
            range: NSRange(location: 0, length: text.length)
        )
        applyMarkdown(to: text, color: color, showsMarkers: showsMarkers, highlights: highlights)
        text.endEditing()
    }

    private static func applyMarkdown(
        to storage: NSMutableAttributedString,
        color: NSColor,
        showsMarkers: Bool,
        highlights: [NSRange]
    ) {
        let spans = InlineMarkdown.spans(in: storage.string)
        for span in spans {
            storage.addAttribute(.foregroundColor, value: NSColor.tertiaryLabelColor, range: span.range)
            storage.addAttribute(.foregroundColor, value: color, range: span.content)

            switch span.style {
            case .bold:
                addTrait(.boldFontMask, to: storage, in: span.content)
            case .italic:
                addTrait(.italicFontMask, to: storage, in: span.content)
            case .code:
                let size = (storage.attribute(.font, at: span.content.location, effectiveRange: nil) as? NSFont ?? font).pointSize
                let codeFont = NSFont.monospacedSystemFont(ofSize: size - 1, weight: .regular)
                storage.addAttribute(.font, value: codeFont, range: span.content)
            case .strikethrough:
                storage.addAttribute(.strikethroughStyle, value: NSUnderlineStyle.single.rawValue, range: span.content)
            case .tag:
                // The "#" is part of the tag, so it is tinted too. Clicking one filters by it.
                storage.addAttribute(.foregroundColor, value: NSColor.controlAccentColor, range: span.range)
                storage.addAttribute(.cursor, value: NSCursor.pointingHand, range: span.range)
            case .link:
                // One that leads nowhere does not look as if it could be clicked.
                guard span.url != nil else { continue }
                storage.addAttribute(.cursor, value: NSCursor.pointingHand, range: span.content)
                storage.addAttribute(.foregroundColor, value: NSColor.linkColor, range: span.content)
                storage.addAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue, range: span.content)
            }
        }
        if !showsMarkers {
            // Last, so no style around a marker makes it larger again.
            for span in spans {
                hideMarkers(of: span, in: storage)
            }
        }
        let tags = spans.filter { $0.style == .tag }.map(\.range)
        for range in highlights where NSMaxRange(range) <= storage.length {
            if tags.contains(where: { NSIntersectionRange($0, range).length == range.length }) {
                // A tag has its colour already, and a fill behind it fights that.
                addTrait(.boldFontMask, to: storage, in: range)
            } else {
                // Drawn by the view, which rounds it. A background attribute cannot be.
                storage.addAttribute(searchMatch, value: true, range: range)
            }
        }
    }

    /// Leaves the markers in the text, so places in it mean the same whether
    /// they show or not, but too small to see. A link shows only its title,
    /// and its address comes back with the markers of the row being edited.
    /// One that leads nowhere keeps its markers, and a tag keeps its "#".
    private static func hideMarkers(of span: InlineMarkdown.Span, in storage: NSMutableAttributedString) {
        var attributes: [NSAttributedString.Key: Any] = [.font: hiddenFont, .foregroundColor: NSColor.clear]
        switch span.style {
        case .tag:
            return
        case .link:
            guard span.url != nil else { return }
            attributes[.underlineStyle] = 0
        case .code:
            // Room on each side for the background the text view draws.
            attributes[.kern] = codePadding
        case .bold, .italic, .strikethrough:
            break
        }
        let end = NSMaxRange(span.content)
        for marker in [
            NSRange(location: span.range.location, length: span.content.location - span.range.location),
            NSRange(location: end, length: NSMaxRange(span.range) - end),
        ] where marker.length > 0 {
            storage.addAttributes(attributes, range: marker)
        }
    }

    /// How far the background of inline code reaches past its text on each side.
    static let codePadding: CGFloat = 4

    private static let hiddenFont = NSFont.systemFont(ofSize: 0.01)

    /// Adds a trait on top of whatever font is there, so bold and italic combine.
    private static func addTrait(_ trait: NSFontTraitMask, to storage: NSMutableAttributedString, in range: NSRange) {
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
