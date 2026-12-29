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
    /// Every tag in the outline with the number of rows that have it, most used first.
    func rowCellTagNames(_ cell: RowCellView) -> [(name: String, count: Int)]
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
    static let indentWidth: CGFloat = 24

    let rowTextView = RowTextView.make()
    weak var delegate: RowCellDelegate?
    private(set) var nodeID: UUID?

    private let disclosure = NSButton()
    private let bullet = BulletButton()
    private let bulletDisc = BulletHoverDisc()
    /// The tint of the bullet when the pointer is not on it.
    private var bulletTint: NSColor?
    private let meta = RowMetaView()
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
    /// The row above is this row's parent, so its guide starts here.
    private var isFirstChild = false
    /// The depth of the row below. A guide ends in this row when that row
    /// is no deeper than the guide's level.
    private var nextDepth = 0
    private var showsHalo = false
    /// Whether the row shows as part of a selection of whole rows.
    var isRowSelected = false {
        didSet {
            if isRowSelected != oldValue {
                needsDisplay = true
                if !isRowSelected {
                    endPour()
                }
            }
        }
    }
    /// While the band of a row that just joined the selection runs across it:
    /// from which side, and since when.
    private var pour: (fromTop: Bool, start: CFTimeInterval)?
    private var pourTimer: Timer?
    private static let pourDuration: CFTimeInterval = 0.05

    /// The band runs into the row from the side the selection came from, so
    /// a selection that grows row by row reads as one movement.
    func pourSelection(fromTop: Bool) {
        guard window != nil, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        endPour()
        pour = (fromTop, CACurrentMediaTime())
        let timer = Timer(timeInterval: 1.0 / 120, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let pour = self.pour else { return }
                self.needsDisplay = true
                if CACurrentMediaTime() - pour.start >= Self.pourDuration {
                    self.endPour()
                }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        pourTimer = timer
        needsDisplay = true
    }

    private func endPour() {
        pourTimer?.invalidate()
        pourTimer = nil
        if pour != nil {
            pour = nil
            needsDisplay = true
        }
    }
    /// Whether the row is the first or the last of a block of selected rows.
    var startsSelection = false {
        didSet {
            if startsSelection != oldValue {
                needsDisplay = true
            }
        }
    }
    var endsSelection = false {
        didSet {
            if endsSelection != oldValue {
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
        meta.meta.isEmpty ? 0 : ceil(meta.intrinsicContentSize.width)
    }
    var isDraggable: Bool {
        get { bullet.isDraggable }
        set { bullet.isDraggable = newValue }
    }
    /// The band that fades away after the row was dropped.
    private var flashBand: NSView?
    private var search = OutlineSearch()
    /// True for a row a filter shows only because a row under it matched.
    private var isContext = false
    private var shown: Shown?

    /// Everything a row draws from. Two equal values draw the same row.
    private struct Shown: Equatable {
        var node: OutlineNode
        var depth: Int
        var hasChildren: Bool
        var meta: RowMeta
        var search: OutlineSearch
        var isContext: Bool
        var sectionTitle: String?
        var sectionCount: Int?
        var crumb: String?
        var isNoteOpen: Bool
        var hasGapAbove: Bool
        var isFirstChild: Bool
        var nextDepth: Int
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
        disclosure.contentTintColor = RowStyle.restingChevron
        disclosure.setAccessibilityLabel("Collapse or expand")
        bullet.wantsLayer = true
        bulletDisc.translatesAutoresizingMaskIntoConstraints = false
        addSubview(bulletDisc, positioned: .below, relativeTo: bullet)
        bullet.onHover = { [weak self] isHovered in
            guard let self else { return }
            bulletDisc.setShown(isHovered)
            bullet.contentTintColor = isHovered ? .labelColor : bulletTint
        }
        bullet.onPress = { [weak self] isPressed in
            guard let self else { return }
            bulletDisc.showPress(isPressed)
            bullet.showPress(isPressed)
        }
        bullet.onDrag = { [weak self] event in
            guard let self else { return }
            delegate?.rowCell(self, beginDragWith: event)
        }

        rowTextView.delegate = self
        rowTextView.keyHandler = self
        addSubview(rowTextView)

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
            bullet.heightAnchor.constraint(equalToConstant: 20),
            bulletDisc.widthAnchor.constraint(equalToConstant: 20),
            bulletDisc.heightAnchor.constraint(equalToConstant: 20),
            bulletDisc.centerXAnchor.constraint(equalTo: bullet.centerXAnchor),
            bulletDisc.centerYAnchor.constraint(equalTo: bullet.centerYAnchor),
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
        meta rowMeta: RowMeta,
        search: OutlineSearch = OutlineSearch(),
        isContext: Bool = false,
        sectionTitle: String? = nil,
        sectionCount: Int? = nil,
        sectionIsUrgent: Bool = false,
        crumb crumbText: String? = nil,
        isNoteOpen: Bool = false,
        hasGapAbove: Bool = false,
        isFirstChild: Bool = false,
        nextDepth: Int = 0
    ) -> Bool {
        let wanted = Shown(
            node: node,
            depth: depth,
            hasChildren: hasChildren,
            meta: rowMeta,
            search: search,
            isContext: isContext,
            sectionTitle: sectionTitle,
            sectionCount: sectionCount,
            crumb: crumbText,
            isNoteOpen: isNoteOpen,
            hasGapAbove: hasGapAbove,
            isFirstChild: isFirstChild,
            nextDepth: nextDepth
        )
        guard wanted != shown else { return false }
        shown = wanted
        // The group's name, in the urgent colour for late work, then how many are left in it.
        let title = NSMutableAttributedString(string: sectionTitle ?? "", attributes: [
            .font: NSFont.systemFont(ofSize: 11, weight: .semibold),
            .foregroundColor: sectionIsUrgent ? RowStyle.urgentText : RowStyle.secondaryText,
        ])
        if let sectionCount, sectionTitle != nil {
            title.append(NSAttributedString(string: "  \(sectionCount)", attributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular),
                .foregroundColor: RowStyle.secondaryText,
            ]))
        }
        sectionLabel.attributedStringValue = title
        sectionLabel.isHidden = sectionTitle == nil
        if nodeID != node.id {
            isHovered = false
        }
        crumbTitle = crumbText ?? ""
        showCrumb()
        if crumb.isHidden != (crumbText == nil) {
            crumb.isHidden = crumbText == nil
            updateTrackingAreas()
        }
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
        let isSameRow = nodeID == node.id
        var sweeps = false
        if nodeID != node.id {
            bullet.endHover()
            endSweep()
            endCascade()
        } else if isCompleted != node.isCompleted, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            // The check comes and goes softly when a task is ticked in place.
            let fade = CATransition()
            fade.type = .fade
            fade.duration = 0.12
            fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
            bullet.layer?.add(fade, forKey: "check")
            if node.isCompleted {
                drawTick()
            }
            sweeps = window != nil
            endSweep()
            // The line is drawn across first, and the text takes it over at the end.
            isSweeping = sweeps && node.isCompleted
        }
        nodeID = node.id
        self.search = search
        self.isContext = isContext
        isCompleted = node.isCompleted
        let moves = isSameRow && window != nil && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let indent = CGFloat(depth - self.depth) * Self.indentWidth
        self.depth = depth
        self.isFirstChild = isFirstChild
        self.nextDepth = nextDepth
        showsHalo = node.kind == .bullet && node.isCollapsed && hasChildren
        meta.set(rowMeta, animated: isSameRow)
        updateInsets()
        if moves, indent != 0 {
            glide(by: indent)
        }
        needsDisplay = true

        if disclosure.isHidden == hasChildren {
            disclosure.isHidden = !hasChildren
            updateTrackingAreas()
            if moves, hasChildren {
                // The arrow of a row that just got its first child.
                let appear = CABasicAnimation(keyPath: "opacity")
                appear.fromValue = 0
                appear.toValue = 1
                appear.duration = 0.15
                appear.timingFunction = CAMediaTimingFunction(name: .easeOut)
                disclosure.layer?.add(appear, forKey: "appear")
            }
        }
        Self.set(symbol(node.isCollapsed ? "chevron.right" : "chevron.down", size: 9), tint: nil, on: disclosure)
        if isSameRow, hasChildren, isCollapsed != node.isCollapsed {
            turnChevron(isCollapsing: node.isCollapsed)
        }
        isCollapsed = node.isCollapsed

        bullet.zoomsOnClick = node.kind == .bullet
        switch node.kind {
        case .bullet:
            bulletTint = isContext ? RowStyle.contextGlyph
                : node.isCollapsed && hasChildren ? .labelColor : RowStyle.glyph
            Self.set(symbol("circle.fill", size: 5), tint: bullet.isHovered ? .labelColor : bulletTint, on: bullet)
        case .task:
            bulletTint = node.isCompleted ? .controlAccentColor : RowStyle.glyph
            Self.set(symbol(node.isCompleted ? "checkmark.circle.fill" : "circle", size: 14), tint: bulletTint, on: bullet)
        }

        if rowTextView.string != node.text {
            rowTextView.string = node.text
        }
        restyle()
        if sweeps {
            sweep(isCompleting: node.isCompleted)
        }
        showNote(of: node, isOpen: isNoteOpen, animated: isSameRow)
        return true
    }

    /// Shows nothing for a row without a note, one line of a note that is
    /// closed, and all of one that is open.
    private func showNote(of node: OutlineNode, isOpen: Bool, animated: Bool) {
        let showsPreview = !isOpen && node.hasNote
        let opens = isOpen && noteTextView?.isHidden != false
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
        if opens, let noteTextView {
            // From the grey of the closed line to full ink.
            if animated, node.hasNote, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                noteTextView.alphaValue = 0.66
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = 0.12
                    context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                    noteTextView.animator().alphaValue = 1
                }
                unroll(noteTextView)
            } else {
                noteTextView.alphaValue = 1
            }
        }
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

    // MARK: Path

    private var crumbTitle = ""
    /// The path over a task in Today, and the arrow of a row with children,
    /// stay faint until the pointer is on the row.
    private var isHovered = false {
        didSet {
            if isHovered != oldValue {
                showCrumb()
                showChevron()
            }
        }
    }

    private func showChevron() {
        let tint = isHovered ? RowStyle.glyph : RowStyle.restingChevron
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, window != nil else {
            disclosure.contentTintColor = tint
            return
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.12
            disclosure.animator().contentTintColor = tint
        }
    }
    private var hoverArea: NSTrackingArea?

    private func showCrumb() {
        crumb.attributedTitle = NSAttributedString(string: crumbTitle, attributes: [
            .font: NSFont.systemFont(ofSize: 12),
            .foregroundColor: isHovered ? RowStyle.secondaryText : RowStyle.faintText,
        ])
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverArea {
            removeTrackingArea(hoverArea)
            self.hoverArea = nil
        }
        guard !crumb.isHidden || !disclosure.isHidden else {
            isHovered = false
            return
        }
        let area = NSTrackingArea(
            rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self
        )
        addTrackingArea(area)
        hoverArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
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

    /// The first line of a note that opens is where the closed line was. The
    /// lines under it come one after another, as if the note were unrolled.
    private func unroll(_ view: NSView) {
        guard let layer = view.layer else { return }
        let height = RowStyle.noteLineHeight
        let lines = 8
        let now = layer.convertTime(CACurrentMediaTime(), from: nil)
        let mask = CALayer()
        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak layer, weak mask] in
            if let layer, layer.mask === mask {
                layer.mask = nil
            }
        }
        for line in 0..<lines {
            // A text view's layer counts from the top, as the view does. The
            // last part takes every line further down.
            let part = CALayer()
            part.backgroundColor = .black
            part.frame = CGRect(
                x: -100, y: CGFloat(line) * height, width: 10_000, height: line == lines - 1 ? 100_000 : height
            )
            mask.addSublayer(part)
            guard line > 0 else { continue }
            let appear = CABasicAnimation(keyPath: "opacity")
            appear.fromValue = 0
            appear.toValue = 1
            appear.beginTime = now + 0.04 + 0.06 * Double(line - 1)
            appear.duration = 0.14
            appear.fillMode = .backwards
            appear.timingFunction = CAMediaTimingFunction(name: .easeOut)
            part.add(appear, forKey: "appear")
        }
        layer.mask = mask
        CATransaction.commit()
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
        if isContext {
            // Stays light, so the rows that matched are the ones that stand out.
        } else if isHeading {
            emphasis = hasBold ? .plainHeading : .heading
        } else if isParent, !hasBold {
            emphasis = .parent
        }
        RowStyle.apply(
            to: storage,
            isCompleted: isCompleted,
            emphasis: emphasis,
            isDimmed: isContext,
            showsMarkers: rowTextView.showsMarkers,
            highlights: search.ranges(in: storage.string)
        )
        if isSweeping {
            storage.removeAttribute(.strikethroughStyle, range: NSRange(location: 0, length: storage.length))
        }
        rowTextView.typingAttributes = RowStyle.baseAttributes(
            isCompleted: isCompleted, emphasis: emphasis, isDimmed: isContext
        )
        rowTextView.invalidateIntrinsicContentSize()
    }

    // MARK: Folding

    private var isCollapsed = false

    /// The arrow turns a quarter from where it pointed.
    private func turnChevron(isCollapsing: Bool) {
        guard let layer = disclosure.layer, window != nil,
              !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        let center = CGPoint(x: disclosure.bounds.midX, y: disclosure.bounds.midY)
        var from = CATransform3DMakeTranslation(center.x, center.y, 0)
        // A layer turns the other way in a view that counts from the top.
        let quarter = CGFloat.pi / 2 * (disclosure.isFlipped ? 1 : -1)
        from = CATransform3DRotate(from, isCollapsing ? quarter : -quarter, 0, 0, 1)
        from = CATransform3DTranslate(from, -center.x, -center.y, 0)
        let turn = CABasicAnimation(keyPath: "transform")
        turn.fromValue = from
        turn.toValue = CATransform3DIdentity
        turn.duration = 0.16
        turn.timingFunction = CAMediaTimingFunction(name: .easeOut)
        layer.add(turn, forKey: "turn")
    }

    // MARK: Completing

    /// True while the line through a task just completed is still being drawn.
    private var isSweeping = false
    private var sweepLayer: CAShapeLayer?

    private static let settle = CAMediaTimingFunction(controlPoints: 0.2, 0.8, 0.2, 1)
    /// How long the tick takes to be drawn, which the line through the words waits for.
    private static let tickDuration: CFTimeInterval = 0.2

    /// The tick is drawn from left to right, as a pen would. The image is
    /// already the ticked one, so a patch of its own colour covers the tick
    /// and draws back to the right.
    private func drawTick() {
        guard let layer = bullet.layer else { return }
        let cover = CALayer()
        cover.anchorPoint = CGPoint(x: 1, y: 0.5)
        cover.bounds = CGRect(x: 0, y: 0, width: 10, height: 9)
        cover.position = CGPoint(x: bullet.bounds.midX + 5, y: bullet.bounds.midY)
        effectiveAppearance.performAsCurrentDrawingAppearance {
            cover.backgroundColor = NSColor.controlAccentColor.cgColor
        }
        layer.addSublayer(cover)

        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak cover] in
            cover?.removeFromSuperlayer()
        }
        let draw = CABasicAnimation(keyPath: "bounds.size.width")
        draw.fromValue = 10
        draw.toValue = 0
        draw.beginTime = layer.convertTime(CACurrentMediaTime(), from: nil) + 0.06
        draw.duration = Self.tickDuration
        draw.fillMode = .both
        draw.isRemovedOnCompletion = false
        draw.timingFunction = CAMediaTimingFunction(controlPoints: 0.3, 0.7, 0.2, 1)
        cover.add(draw, forKey: "draw")
        CATransaction.commit()
    }

    /// The bullet of a row that was just made grows in with a small bounce.
    func springBullet() {
        guard let layer = bullet.layer, window != nil else { return }
        let center = CGPoint(x: bullet.bounds.midX, y: bullet.bounds.midY)
        func scaled(_ scale: CGFloat) -> CATransform3D {
            var transform = CATransform3DMakeTranslation(center.x, center.y, 0)
            transform = CATransform3DScale(transform, scale, scale, 1)
            return CATransform3DTranslate(transform, -center.x, -center.y, 0)
        }
        let spring = CAKeyframeAnimation(keyPath: "transform")
        spring.values = [scaled(0.3), scaled(1.18), scaled(0.96), scaled(1)]
        spring.keyTimes = [0, 0.45, 0.75, 1]
        spring.duration = 0.3
        spring.timingFunction = CAMediaTimingFunction(name: .easeOut)
        layer.add(spring, forKey: "spring")
    }

    /// The row slides to its new depth from where it was, `distance` to the left of it.
    func glide(by distance: CGFloat, duration: CFTimeInterval = 0.18) {
        let slide = CABasicAnimation(keyPath: "transform.translation.x")
        slide.fromValue = -distance
        slide.toValue = 0
        slide.isAdditive = true
        slide.duration = duration
        slide.timingFunction = Self.settle
        let parts: [NSView?] = [disclosure, bullet, bulletDisc, rowTextView, notePreview, noteTextView]
        for part in parts {
            part?.layer?.add(slide, forKey: "glide")
        }
    }

    /// One row of a group that is folded away or opened: it fades `delay`
    /// after the others before it, so the rows go and come one by one.
    func cascade(delay: CFTimeInterval, isLeaving: Bool) {
        guard let layer else { return }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = isLeaving ? 1 : 0
        fade.toValue = isLeaving ? 0 : 1
        fade.beginTime = layer.convertTime(CACurrentMediaTime(), from: nil) + delay
        fade.duration = 0.14
        fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
        // A row that left stays away until the table has taken it out.
        fade.fillMode = isLeaving ? .forwards : .backwards
        fade.isRemovedOnCompletion = !isLeaving
        layer.add(fade, forKey: "cascade")
    }

    func endCascade() {
        layer?.removeAnimation(forKey: "cascade")
    }

    /// Draws the line through the words from left to right as a task is
    /// completed, and takes it back the same way when it is not.
    private func sweep(isCompleting: Bool) {
        guard let layer, let font = rowTextView.typingAttributes[.font] as? NSFont else {
            isSweeping = false
            return
        }
        // The line follows on from the tick, and goes back faster than it came.
        let duration = isCompleting ? 0.28 : 0.16
        let wait = isCompleting ? Self.tickDuration : 0
        let timing = isCompleting ? Self.settle : CAMediaTimingFunction(name: .easeIn)
        let start = layer.convertTime(CACurrentMediaTime(), from: nil) + wait
        let fade = CATransition()
        fade.type = .fade
        fade.beginTime = rowTextView.layer?.convertTime(CACurrentMediaTime(), from: nil).advanced(by: wait) ?? 0
        fade.fillMode = .backwards
        fade.duration = duration
        fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
        rowTextView.layer?.add(fade, forKey: "completed")

        // Where the text's own line is: through the middle of the small
        // letters, which sit above the line's baseline by as much as the row raises them.
        let raise = rowTextView.typingAttributes[.baselineOffset] as? CGFloat ?? 0
        let rise = raise + font.xHeight / 2
        let path = CGMutablePath()
        for line in rowTextView.lineBaselines() {
            let y = line.y + (rowTextView.isFlipped ? -rise : rise)
            path.move(to: convert(NSPoint(x: line.minX, y: y), from: rowTextView))
            path.addLine(to: convert(NSPoint(x: line.maxX, y: y), from: rowTextView))
        }
        let line = CAShapeLayer()
        line.frame = bounds
        line.path = path
        line.fillColor = nil
        line.lineWidth = 1
        effectiveAppearance.performAsCurrentDrawingAppearance {
            line.strokeColor = RowStyle.completedText.cgColor
        }
        line.strokeEnd = isCompleting ? 1 : 0
        layer.addSublayer(line)
        sweepLayer = line

        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self, weak line] in
            guard let self, let line, self.sweepLayer === line else { return }
            self.endSweep()
        }
        let draw = CABasicAnimation(keyPath: "strokeEnd")
        draw.fromValue = isCompleting ? 0 : 1
        draw.toValue = isCompleting ? 1 : 0
        draw.beginTime = start
        draw.fillMode = .backwards
        draw.duration = duration
        draw.timingFunction = timing
        line.add(draw, forKey: "draw")
        CATransaction.commit()
    }

    private func endSweep() {
        sweepLayer?.removeFromSuperlayer()
        sweepLayer = nil
        if isSweeping {
            isSweeping = false
            restyle()
        }
    }

    // MARK: Column, guides and halo

    private static let edge: CGFloat = 12
    private static let disclosureWidth: CGFloat = 16
    private static let bulletWidth: CGFloat = 20
    private static var firstLineCenter: CGFloat { RowStyle.topPadding + RowStyle.lineHeight / 2 }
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
            let band = NSRect(
                x: inset + 8, y: 0, width: bounds.width - 2 * inset - 16, height: bounds.height - extraTop
            )
            let shape = Self.band(band, topRadius: startsSelection ? 6 : 0, bottomRadius: endsSelection ? 6 : 0)
            if let pour {
                // Only as much of the band as has run in so far. The view counts from the bottom.
                let part = band.height * min((CACurrentMediaTime() - pour.start) / Self.pourDuration, 1)
                NSGraphicsContext.saveGraphicsState()
                NSRect(x: band.minX, y: pour.fromTop ? band.maxY - part : band.minY, width: band.width, height: part).clip()
                shape.fill()
                NSGraphicsContext.restoreGraphicsState()
            } else {
                shape.fill()
            }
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
            let isNearest = level == depth - 1
            // A guide starts a little under its bullet and stops short of
            // the row that ends it, so it reads as belonging to its rows.
            let starts = isNearest && isFirstChild
            let ends = nextDepth <= level
            let top = bounds.height - extraTop - (starts ? 3 : 0)
            let bottom: CGFloat = ends ? min(7, max(0, top - 1)) : 0
            if isNearest, !disclosure.isHidden {
                // The nearest guide runs right beside this row's arrow, so it
                // breaks there and leaves the arrow room.
                let arrow = bounds.height - Self.firstLineCenter - extraTop
                let gap: CGFloat = 8
                Self.guide(x: x, from: arrow + gap, to: top, roundsStart: true, roundsEnd: starts)
                Self.guide(x: x, from: bottom, to: arrow - gap, roundsStart: ends, roundsEnd: true)
            } else {
                Self.guide(x: x, from: bottom, to: top, roundsStart: ends, roundsEnd: starts)
            }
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

    /// A stretch of indent guide from `from` up to `to`. An end that is not
    /// met by the guide of the next row is rounded.
    private static func guide(x: CGFloat, from: CGFloat, to: CGFloat, roundsStart: Bool, roundsEnd: Bool) {
        guard to > from else { return }
        let rect = NSRect(x: x, y: from, width: 1, height: to - from)
        guard (roundsStart || roundsEnd), rect.height >= 1 else { return rect.fill() }
        let low = roundsStart ? 0.5 : 0, high = roundsEnd ? 0.5 : 0
        NSRect(x: x, y: from + low, width: 1, height: max(0, rect.height - low - high)).fill()
        if roundsStart { NSBezierPath(ovalIn: NSRect(x: x, y: from, width: 1, height: 1)).fill() }
        if roundsEnd { NSBezierPath(ovalIn: NSRect(x: x, y: to - 1, width: 1, height: 1)).fill() }
    }

    /// A band with its upper and lower corners rounded apart. The view's y axis points up.
    private static func band(_ rect: NSRect, topRadius: CGFloat, bottomRadius: CGFloat) -> NSBezierPath {
        let path = NSBezierPath()
        path.move(to: NSPoint(x: rect.minX, y: rect.midY))
        path.appendArc(
            from: NSPoint(x: rect.minX, y: rect.maxY), to: NSPoint(x: rect.midX, y: rect.maxY), radius: topRadius
        )
        path.appendArc(
            from: NSPoint(x: rect.maxX, y: rect.maxY), to: NSPoint(x: rect.maxX, y: rect.midY), radius: topRadius
        )
        path.appendArc(
            from: NSPoint(x: rect.maxX, y: rect.minY), to: NSPoint(x: rect.midX, y: rect.minY), radius: bottomRadius
        )
        path.appendArc(
            from: NSPoint(x: rect.minX, y: rect.minY), to: NSPoint(x: rect.minX, y: rect.midY), radius: bottomRadius
        )
        path.close()
        return path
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

    func rowTextViewTagNames(_ view: RowTextView) -> [(name: String, count: Int)] {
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

    override var attributedStringValue: NSAttributedString {
        didSet { needsDisplay = true }
    }

    override func draw(_ dirtyRect: NSRect) {
        let text = attributedStringValue
        // The same chip a tag has in a row.
        if text.string.contains("#") {
            NSColor.controlAccentColor.withAlphaComponent(0.12).setFill()
            for tag in OutlineTags.tags(in: text.string) {
                fill(behind: tag.range, reach: 3, radius: nil)
            }
        }
        RowStyle.matchFill.setFill()
        text.enumerateAttribute(RowStyle.searchMatch, in: NSRange(location: 0, length: text.length)) { value, range, _ in
            if value != nil {
                fill(behind: range, reach: 0, radius: 3)
            }
        }
        super.draw(dirtyRect)
    }

    /// Fills behind part of the line, as a capsule if no radius is given.
    /// A part the line cuts off gets nothing.
    private func fill(behind range: NSRange, reach: CGFloat, radius: CGFloat?) {
        guard let cell else { return }
        let text = attributedStringValue
        let title = cell.titleRect(forBounds: bounds)
        // A label keeps its text this far from the edge of its cell.
        let padding: CGFloat = 2
        let height = min(RowStyle.noteLineHeight, title.height)
        let before = text.attributedSubstring(from: NSRange(location: 0, length: range.location)).size().width
        let width = text.attributedSubstring(from: range).size().width
        let back = NSRect(
            x: title.minX + padding + before - reach,
            y: title.midY - height / 2 + 1,
            width: width + reach * 2,
            height: height - 2
        )
        guard back.maxX <= bounds.maxX else { return }
        let radius = radius ?? back.height / 2
        NSBezierPath(roundedRect: back, xRadius: radius, yRadius: radius).fill()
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
