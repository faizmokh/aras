import AppKit
import OutlineCore

@MainActor
protocol RowCellDelegate: AnyObject {
    func rowCell(_ cell: RowCellView, didChangeText text: String)
    func rowCell(_ cell: RowCellView, didChangeNote note: String)
    func rowCellDidClickNote(_ cell: RowCellView)
    /// The caret left the note.
    func rowCellDidLeaveNote(_ cell: RowCellView)
    /// Returns whether the command was handled.
    func rowCell(_ cell: RowCellView, perform command: RowCommand) -> Bool
    /// Returns whether the paste was handled.
    func rowCell(_ cell: RowCellView, pasteMultiline text: String) -> Bool
    func rowCellDidFocus(_ cell: RowCellView)
    func rowCellBreakTypingRun(_ cell: RowCellView)
    /// The Markdown markers came or went, and the text wraps differently for it.
    func rowCellDidRewrap(_ cell: RowCellView)
    func rowCellDidToggleDisclosure(_ cell: RowCellView)
    func rowCellDidClickBullet(_ cell: RowCellView)
    func rowCell(_ cell: RowCellView, didClickTag name: String)
    func rowCellDidClickCrumb(_ cell: RowCellView)
    func rowCellTagNames(_ cell: RowCellView) -> [String]
    /// Returns whether there were rows to paste.
    func rowCell(_ cell: RowCellView, pasteRowsFrom pasteboard: NSPasteboard) -> Bool
    /// A Shift-click in the text. Returns whether it selected rows.
    func rowCellExtendSelection(_ cell: RowCellView) -> Bool
    /// The mouse went down in the text and is now at `point` in the window.
    func rowCell(_ cell: RowCellView, dragSelectingTo point: NSPoint)
    func rowCellDidEndDragSelecting(_ cell: RowCellView)
    /// The bullet is being dragged.
    func rowCell(_ cell: RowCellView, beginDragWith event: NSEvent)
}

/// One row of the outline: disclosure arrow, bullet or checkbox, and the text, with
/// the note under it.
final class RowCellView: NSTableCellView, NSTextViewDelegate, RowTextViewKeyHandling {
    static let reuseIdentifier = NSUserInterfaceItemIdentifier("RowCell")
    private static let indentWidth: CGFloat = 24

    let rowTextView = RowTextView.make()
    weak var delegate: RowCellDelegate?
    private(set) var nodeID: UUID?

    private let disclosure = NSButton()
    private let bullet = BulletButton()
    private let meta = NSTextField(labelWithString: "")
    /// Shown above the first row of a group in a flat list, such as "Overdue".
    private let sectionLabel = NSTextField(labelWithString: "")
    /// Where the row lives in the outline, shown above it in a flat list.
    private let crumb = NSButton()
    /// The note on one line, while the caret is somewhere else.
    private let notePreview = NotePreviewField(labelWithString: "")
    /// The whole note, to type in. Made when a note is first opened in this
    /// cell, since most rows never need one.
    private(set) var noteTextView: RowTextView?
    /// Holds the text to the bottom of the row, or to the preview below it.
    private var textBottom: NSLayoutConstraint?
    /// Holds the open note to the bottom of the row.
    private var noteBottom: NSLayoutConstraint?
    private var textTop: NSLayoutConstraint?
    private var firstLine: NSLayoutConstraint?
    /// The height the section title and breadcrumb add above the text.
    private var extraTop: CGFloat = 0
    private var leading: NSLayoutConstraint?
    private var trailing: NSLayoutConstraint?
    private var isCompleted = false
    private var isHeading = false
    /// Whether the row groups others further in.
    private var isParent = false
    private var depth = 0
    private var showsHalo = false
    /// Whether the row shows as part of a selection of whole rows.
    var isRowSelected = false {
        didSet {
            if isRowSelected != oldValue {
                needsDisplay = true
            }
        }
    }
    /// Whether the row is on the move. It fades where it was.
    var isBeingDragged = false {
        didSet {
            if isBeingDragged != oldValue {
                alphaValue = isBeingDragged ? 0.35 : 1
            }
        }
    }
    /// Whether dragged rows would go under this one.
    var isDropParent = false {
        didSet {
            if isDropParent != oldValue {
                needsDisplay = true
            }
        }
    }
    /// How much of the row's right end the note there takes up.
    var metaWidth: CGFloat {
        meta.stringValue.isEmpty ? 0 : ceil(meta.intrinsicContentSize.width)
    }
    var isDraggable: Bool {
        get { bullet.isDraggable }
        set { bullet.isDraggable = newValue }
    }
    /// The band that fades away after the row was dropped.
    private var flashBand: NSView?
    private var search = OutlineSearch()
    private var shown: Shown?

    /// Everything a row draws from. Two equal values draw the same row.
    private struct Shown: Equatable {
        var node: OutlineNode
        var depth: Int
        var hasChildren: Bool
        var meta: String
        var metaIsUrgent: Bool
        var search: OutlineSearch
        var sectionTitle: String?
        var crumb: String?
        var isNoteOpen: Bool
        var hasGapAbove: Bool
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)

        for (button, action) in [(disclosure, #selector(toggleDisclosure)), (bullet, #selector(clickBullet))] {
            button.isBordered = false
            button.imagePosition = .imageOnly
            button.title = ""
            button.target = self
            button.action = action
            button.refusesFirstResponder = true
            button.translatesAutoresizingMaskIntoConstraints = false
            addSubview(button)
        }
        disclosure.contentTintColor = RowStyle.glyph
        bullet.onDrag = { [weak self] event in
            guard let self else { return }
            delegate?.rowCell(self, beginDragWith: event)
        }

        rowTextView.delegate = self
        rowTextView.keyHandler = self
        addSubview(rowTextView)

        meta.font = RowStyle.metaFont
        meta.textColor = RowStyle.secondaryText
        meta.translatesAutoresizingMaskIntoConstraints = false
        meta.setContentHuggingPriority(.required, for: .horizontal)
        meta.setContentCompressionResistancePriority(.required, for: .horizontal)
        addSubview(meta)

        sectionLabel.font = .systemFont(ofSize: 11, weight: .semibold)
        sectionLabel.textColor = RowStyle.secondaryText
        sectionLabel.translatesAutoresizingMaskIntoConstraints = false
        sectionLabel.isHidden = true
        addSubview(sectionLabel)

        crumb.isBordered = false
        crumb.title = ""
        crumb.alignment = .left
        crumb.lineBreakMode = .byTruncatingHead
        crumb.target = self
        crumb.action = #selector(clickCrumb)
        crumb.refusesFirstResponder = true
        crumb.toolTip = "Show in outline"
        crumb.translatesAutoresizingMaskIntoConstraints = false
        crumb.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        crumb.isHidden = true
        addSubview(crumb)

        notePreview.isHidden = true
        notePreview.translatesAutoresizingMaskIntoConstraints = false
        notePreview.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        notePreview.setAccessibilityLabel("Note")
        notePreview.onClick = { [weak self] in
            guard let self else { return }
            delegate?.rowCellDidClickNote(self)
        }
        addSubview(notePreview)
        let textBottom = rowTextView.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -RowStyle.bottomPadding)
        self.textBottom = textBottom

        let textTop = rowTextView.topAnchor.constraint(equalTo: topAnchor, constant: RowStyle.topPadding)
        self.textTop = textTop
        let firstLine = disclosure.centerYAnchor.constraint(equalTo: topAnchor, constant: Self.firstLineCenter)
        self.firstLine = firstLine

        let leading = disclosure.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Self.edge)
        self.leading = leading
        let trailing = meta.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16)
        self.trailing = trailing
        NSLayoutConstraint.activate([
            textTop,
            firstLine,
            sectionLabel.leadingAnchor.constraint(equalTo: rowTextView.leadingAnchor, constant: Self.textInset),
            sectionLabel.topAnchor.constraint(equalTo: topAnchor, constant: 12),
            crumb.leadingAnchor.constraint(equalTo: rowTextView.leadingAnchor, constant: Self.textInset),
            crumb.trailingAnchor.constraint(lessThanOrEqualTo: meta.trailingAnchor),
            crumb.bottomAnchor.constraint(equalTo: rowTextView.topAnchor, constant: 2),
            leading,
            trailing,
            meta.centerYAnchor.constraint(equalTo: disclosure.centerYAnchor),
            disclosure.widthAnchor.constraint(equalToConstant: 16),
            bullet.leadingAnchor.constraint(equalTo: disclosure.trailingAnchor),
            bullet.widthAnchor.constraint(equalToConstant: 20),
            bullet.centerYAnchor.constraint(equalTo: disclosure.centerYAnchor),
            rowTextView.leadingAnchor.constraint(equalTo: bullet.trailingAnchor, constant: 4),
            rowTextView.trailingAnchor.constraint(equalTo: meta.leadingAnchor, constant: -12),
            textBottom,
            notePreview.leadingAnchor.constraint(equalTo: rowTextView.leadingAnchor),
            notePreview.trailingAnchor.constraint(equalTo: rowTextView.trailingAnchor),
            notePreview.topAnchor.constraint(equalTo: rowTextView.bottomAnchor, constant: Self.noteGap),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("RowCellView is created in code")
    }

    /// `meta` is the short note at the row's right edge: task progress, a hidden
    /// child count or a due date. `sectionTitle` and `crumb` are for a flat
    /// list, where a row is shown away from its place in the outline.
    /// `hasGapAbove` is for a row that starts or follows a group of rows.
    /// Returns whether the row changed, so a row that is already right costs
    /// nothing to configure again.
    @discardableResult
    func configure(
        node: OutlineNode,
        depth: Int,
        hasChildren: Bool,
        meta text: String,
        metaIsUrgent: Bool,
        search: OutlineSearch = OutlineSearch(),
        sectionTitle: String? = nil,
        crumb crumbText: String? = nil,
        isNoteOpen: Bool = false,
        hasGapAbove: Bool = false
    ) -> Bool {
        let wanted = Shown(
            node: node,
            depth: depth,
            hasChildren: hasChildren,
            meta: text,
            metaIsUrgent: metaIsUrgent,
            search: search,
            sectionTitle: sectionTitle,
            crumb: crumbText,
            isNoteOpen: isNoteOpen,
            hasGapAbove: hasGapAbove
        )
        guard wanted != shown else { return false }
        shown = wanted
        sectionLabel.stringValue = sectionTitle ?? ""
        sectionLabel.isHidden = sectionTitle == nil
        crumb.attributedTitle = NSAttributedString(string: crumbText ?? "", attributes: [
            .font: NSFont.systemFont(ofSize: 12),
            .foregroundColor: RowStyle.secondaryText,
        ])
        crumb.isHidden = crumbText == nil
        isHeading = depth == 0 && hasChildren
        isParent = depth > 0 && hasChildren
        extraTop = (sectionTitle == nil ? 0 : Self.sectionHeight) + (crumbText == nil ? 0 : Self.crumbHeight)
            + (hasGapAbove ? RowStyle.groupGap : 0)
        textTop?.constant = RowStyle.topPadding + extraTop
        firstLine?.constant = Self.firstLineCenter + extraTop
        if nodeID != node.id {
            flashBand?.removeFromSuperview()
            flashBand = nil
        }
        nodeID = node.id
        self.search = search
        isCompleted = node.isCompleted
        self.depth = depth
        showsHalo = node.kind == .bullet && node.isCollapsed && hasChildren
        meta.stringValue = text
        meta.textColor = metaIsUrgent ? RowStyle.urgentText : RowStyle.secondaryText
        updateInsets()
        needsDisplay = true

        if disclosure.isHidden == hasChildren {
            disclosure.isHidden = !hasChildren
        }
        Self.set(symbol(node.isCollapsed ? "chevron.right" : "chevron.down", size: 9), tint: nil, on: disclosure)

        switch node.kind {
        case .bullet:
            Self.set(
                symbol("circle.fill", size: 5),
                tint: node.isCollapsed && hasChildren ? .labelColor : RowStyle.glyph,
                on: bullet
            )
        case .task:
            Self.set(
                symbol(node.isCompleted ? "checkmark.circle.fill" : "circle", size: 14),
                tint: node.isCompleted ? .controlAccentColor : RowStyle.glyph,
                on: bullet
            )
        }

        if rowTextView.string != node.text {
            rowTextView.string = node.text
        }
        restyle()
        showNote(of: node, isOpen: isNoteOpen)
        return true
    }

    /// Shows nothing for a row without a note, one line of a note that is
    /// closed, and all of one that is open.
    private func showNote(of node: OutlineNode, isOpen: Bool) {
        let showsPreview = !isOpen && node.hasNote
        if showsPreview {
            let line = search.preview(of: node.note)
            let text = NSMutableAttributedString(string: line)
            RowStyle.applyNote(to: text, color: RowStyle.secondaryText, highlights: search.ranges(in: line))
            text.addAttribute(.paragraphStyle, value: Self.oneLine, range: NSRange(location: 0, length: text.length))
            notePreview.attributedStringValue = text
        }
        notePreview.isHidden = !showsPreview

        if isOpen {
            let noteTextView = noteTextView ?? makeNoteTextView()
            noteTextView.outlineUndoManager = rowTextView.outlineUndoManager
            if noteTextView.string != node.note {
                noteTextView.string = node.note
            }
            restyleNote()
        }
        noteTextView?.isHidden = !isOpen
        textBottom?.constant = -RowStyle.bottomPadding
            - (showsPreview ? Self.noteGap + RowStyle.noteLineHeight : 0)
        // Never both at once, which could not be satisfied.
        if isOpen {
            textBottom?.isActive = false
            noteBottom?.isActive = true
        } else {
            noteBottom?.isActive = false
            textBottom?.isActive = true
        }
    }

    private func makeNoteTextView() -> RowTextView {
        let view = RowTextView.makeNote()
        view.delegate = self
        view.keyHandler = self
        addSubview(view)
        noteTextView = view
        noteBottom = view.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -RowStyle.bottomPadding)
        NSLayoutConstraint.activate([
            view.leadingAnchor.constraint(equalTo: rowTextView.leadingAnchor),
            view.trailingAnchor.constraint(equalTo: rowTextView.trailingAnchor),
            view.topAnchor.constraint(equalTo: rowTextView.bottomAnchor, constant: Self.noteGap),
        ])
        return view
    }

    private func restyleNote() {
        guard let noteTextView, let storage = noteTextView.textStorage else { return }
        RowStyle.applyNote(
            to: storage, showsMarkers: noteTextView.showsMarkers, highlights: search.ranges(in: storage.string)
        )
        noteTextView.typingAttributes = RowStyle.noteAttributes()
        noteTextView.invalidateIntrinsicContentSize()
    }

    private static let noteGap: CGFloat = 1
    private static let oneLine: NSParagraphStyle = {
        let style = NSMutableParagraphStyle()
        style.setParagraphStyle(RowStyle.paragraphStyle(lineHeight: RowStyle.noteLineHeight))
        style.lineBreakMode = .byTruncatingTail
        return style
    }()

    private func restyle() {
        guard let storage = rowTextView.textStorage else { return }
        // Bold words would not stand out in a row that is heavy all over.
        let hasBold = (isHeading || isParent)
            && InlineMarkdown.spans(in: storage.string).contains { $0.style == .bold }
        var emphasis = RowStyle.Emphasis.none
        if isHeading {
            emphasis = hasBold ? .plainHeading : .heading
        } else if isParent, !hasBold {
            emphasis = .parent
        }
        RowStyle.apply(
            to: storage,
            isCompleted: isCompleted,
            emphasis: emphasis,
            showsMarkers: rowTextView.showsMarkers,
            highlights: search.ranges(in: storage.string)
        )
        rowTextView.typingAttributes = RowStyle.baseAttributes(isCompleted: isCompleted, emphasis: emphasis)
        rowTextView.invalidateIntrinsicContentSize()
    }

    // MARK: Column, guides and halo

    private static let edge: CGFloat = 12
    private static let disclosureWidth: CGFloat = 16
    private static let bulletWidth: CGFloat = 20
    private static let firstLineCenter = RowStyle.topPadding + RowStyle.lineHeight / 2
    private static let sectionHeight: CGFloat = 32
    private static let crumbHeight: CGFloat = 17
    /// How far a text view's text starts in from its own edge.
    private static let textInset: CGFloat = 5

    /// The space on each side that centres the outline's column in a wide window.
    private var columnInset: CGFloat {
        Self.columnInset(width: bounds.width)
    }

    static func columnInset(width: CGFloat) -> CGFloat {
        max(0, floor((width - RowStyle.columnWidth) / 2))
    }

    /// The horizontal centre of the bullet of a row at `depth`.
    private func bulletCenter(depth: Int) -> CGFloat {
        Self.bulletCenter(depth: depth, width: bounds.width)
    }

    static func bulletCenter(depth: Int, width: CGFloat) -> CGFloat {
        columnInset(width: width) + edge + CGFloat(depth) * indentWidth + disclosureWidth + bulletWidth / 2
    }

    /// The depth whose bullets are nearest to `x`. Below zero left of them all.
    static func depth(atX x: CGFloat, width: CGFloat) -> Int {
        Int(((x - bulletCenter(depth: 0, width: width)) / indentWidth).rounded())
    }

    private func updateInsets() {
        let inset = columnInset
        let newLeading = inset + Self.edge + CGFloat(depth) * Self.indentWidth
        if leading?.constant != newLeading {
            leading?.constant = newLeading
        }
        if trailing?.constant != -(inset + 16) {
            trailing?.constant = -(inset + 16)
        }
    }

    override func setFrameSize(_ newSize: NSSize) {
        let oldWidth = frame.width
        super.setFrameSize(newSize)
        if oldWidth != newSize.width {
            updateInsets()
        }
        needsDisplay = true
    }

    /// Shows for a moment that this row is the one that just moved.
    func flash() {
        flashBand?.removeFromSuperview()
        // A row that was just made gets its size later, and the band with it.
        let band = FlashBand(frame: bounds)
        band.autoresizingMask = [.width, .height]
        addSubview(band, positioned: .below, relativeTo: subviews.first)
        flashBand = band
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.8
            context.timingFunction = CAMediaTimingFunction(name: .easeIn)
            // With less motion asked for, the band stays and then goes at once.
            band.animator().alphaValue = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0.99 : 0
        } completionHandler: { [weak self, weak band] in
            MainActor.assumeIsolated {
                band?.removeFromSuperview()
                if self?.flashBand === band {
                    self?.flashBand = nil
                }
            }
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)

        if isRowSelected {
            // Rows touch, so the bands join into one block.
            NSColor.controlAccentColor.withAlphaComponent(0.18).setFill()
            let inset = columnInset
            NSRect(
                x: inset + 8, y: 0, width: bounds.width - 2 * inset - 16, height: bounds.height - extraTop
            ).fill()
        }

        if isDropParent {
            NSColor.controlAccentColor.withAlphaComponent(0.16).setFill()
            let band = NSRect(x: columnInset + 8, y: 0, width: bounds.width - 2 * columnInset - 16, height: bounds.height)
            NSBezierPath(roundedRect: band, xRadius: 6, yRadius: 6).fill()
        }

        // One hairline per ancestor, under that ancestor's bullet. Rows touch,
        // so the lines join into continuous indent guides.
        RowStyle.guide.setFill()
        for level in 0..<depth {
            let x = floor(bulletCenter(depth: level))
            NSRect(x: x, y: 0, width: 1, height: bounds.height).fill()
        }

        if !sectionLabel.isHidden {
            // A rule under the group's title, as wide as the column.
            let inset = columnInset
            NSColor.separatorColor.setFill()
            NSRect(x: inset + 35, y: bounds.height - Self.sectionHeight + 2, width: bounds.width - 2 * inset - 51, height: 1)
                .fill()
        }

        if showsHalo {
            // A collapsed bullet wears a halo to show it holds more.
            let center = NSPoint(x: bulletCenter(depth: depth), y: bounds.height - Self.firstLineCenter - extraTop)
            NSColor.quaternaryLabelColor.setFill()
            NSBezierPath(ovalIn: NSRect(x: center.x - 8, y: center.y - 8, width: 16, height: 16)).fill()
        }
    }

    private static var symbols: [String: NSImage] = [:]

    /// One image per symbol, shared by every row. A button that is given the
    /// image it already has does not draw again.
    private func symbol(_ name: String, size: CGFloat) -> NSImage? {
        if let image = Self.symbols[name] {
            return image
        }
        let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: size, weight: .semibold))
        Self.symbols[name] = image
        return image
    }

    private static func set(_ image: NSImage?, tint: NSColor?, on button: NSButton) {
        if button.image !== image {
            button.image = image
        }
        if let tint, button.contentTintColor != tint {
            button.contentTintColor = tint
        }
    }

    @objc private func toggleDisclosure() {
        delegate?.rowCellDidToggleDisclosure(self)
    }

    @objc private func clickCrumb() {
        delegate?.rowCellDidClickCrumb(self)
    }

    @objc private func clickBullet() {
        delegate?.rowCellDidClickBullet(self)
    }

    // MARK: NSTextViewDelegate

    func textDidChange(_ notification: Notification) {
        if let noteTextView, notification.object as? NSTextView === noteTextView {
            restyleNote()
            delegate?.rowCell(self, didChangeNote: noteTextView.string)
            return
        }
        restyle()
        delegate?.rowCell(self, didChangeText: rowTextView.string)
    }

    // MARK: RowTextViewKeyHandling

    func rowTextView(_ view: RowTextView, handle command: RowCommand) -> Bool {
        delegate?.rowCell(self, perform: command) ?? false
    }

    func rowTextView(_ view: RowTextView, pasteMultiline text: String) -> Bool {
        delegate?.rowCell(self, pasteMultiline: text) ?? false
    }

    func rowTextView(_ view: RowTextView, pasteRowsFrom pasteboard: NSPasteboard) -> Bool {
        delegate?.rowCell(self, pasteRowsFrom: pasteboard) ?? false
    }

    func rowTextViewExtendSelection(_ view: RowTextView) -> Bool {
        delegate?.rowCellExtendSelection(self) ?? false
    }

    func rowTextView(_ view: RowTextView, dragSelectingTo point: NSPoint) {
        delegate?.rowCell(self, dragSelectingTo: point)
    }

    func rowTextViewDidEndDragSelecting(_ view: RowTextView) {
        delegate?.rowCellDidEndDragSelecting(self)
    }

    func rowTextViewDidFocus(_ view: RowTextView) {
        delegate?.rowCellDidFocus(self)
    }

    func rowTextViewBreakTypingRun(_ view: RowTextView) {
        delegate?.rowCellBreakTypingRun(self)
    }

    func rowTextViewDidBlur(_ view: RowTextView) {
        if view.isNote {
            delegate?.rowCellDidLeaveNote(self)
        }
    }

    func rowTextViewDidToggleMarkers(_ view: RowTextView) {
        let height = view.intrinsicContentSize.height
        if view.isNote {
            restyleNote()
        } else {
            restyle()
        }
        if view.intrinsicContentSize.height != height {
            delegate?.rowCellDidRewrap(self)
        }
    }

    func rowTextView(_ view: RowTextView, didClickTag name: String) {
        delegate?.rowCell(self, didClickTag: name)
    }

    func rowTextViewTagNames(_ view: RowTextView) -> [String] {
        delegate?.rowCellTagNames(self) ?? []
    }
}

/// One line of a note. A click opens the note.
private final class NotePreviewField: NSTextField {
    var onClick: (() -> Void)?

    override func mouseDown(with event: NSEvent) {
        onClick?()
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .iBeam)
    }

    override func accessibilityPerformPress() -> Bool {
        onClick?()
        return true
    }
}

/// The band behind a row that was just dropped, as wide as the column.
final class FlashBand: NSView {
    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let inset = RowCellView.columnInset(width: bounds.width) + 8
        NSColor.controlAccentColor.withAlphaComponent(0.22).setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: inset, dy: 0), xRadius: 6, yRadius: 6).fill()
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }
}
