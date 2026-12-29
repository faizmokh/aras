import AppKit
import OutlineCore

/// What a key press in a row asks the outline to do.
enum RowCommand {
    case split
    case indent
    case outdent
    case mergeBackward
    case focusPrevious
    case focusNext
    case moveUp
    case moveDown
    case toggleCompleted
    case collapse
    case expand
    case zoomIn
    case zoomOut
    case deleteRow
    /// Opens the palette to choose another parent.
    case moveTo
    /// Selects the row as a whole, in place of its text.
    case selectRow
    case selectAllRows
    /// Goes from the row's text to its note, or back.
    case toggleNote
    /// Escape. Handled only while there is something to dismiss.
    case cancel
}

@MainActor
protocol RowTextViewKeyHandling: AnyObject {
    /// Returns whether the command was handled. If not, the text view does its default.
    func rowTextView(_ view: RowTextView, handle command: RowCommand) -> Bool
    /// Pasted or dropped text with more than one line. Returns whether it was handled.
    func rowTextView(_ view: RowTextView, pasteMultiline text: String) -> Bool
    /// Paste, when there may be whole rows on the pasteboard. Returns whether it was handled.
    func rowTextView(_ view: RowTextView, pasteRowsFrom pasteboard: NSPasteboard) -> Bool
    /// A Shift-click. Returns whether it selected rows, so it selects no text.
    func rowTextViewExtendSelection(_ view: RowTextView) -> Bool
    /// The mouse went down in the text and is now at `point` in the window.
    func rowTextView(_ view: RowTextView, dragSelectingTo point: NSPoint)
    func rowTextViewDidEndDragSelecting(_ view: RowTextView)
    func rowTextViewDidFocus(_ view: RowTextView)
    func rowTextViewDidBlur(_ view: RowTextView)
    /// What was typed so far and what comes next are separate undo steps.
    func rowTextViewBreakTypingRun(_ view: RowTextView)
    /// `showsMarkers` changed, so the text has to be styled again.
    func rowTextViewDidToggleMarkers(_ view: RowTextView)
    /// A click on a `#tag`. `name` has no `#`.
    func rowTextView(_ view: RowTextView, didClickTag name: String)
    /// Every tag in the outline without its `#`, with the number of rows that have it, most used first.
    func rowTextViewTagNames(_ view: RowTextView) -> [(name: String, count: Int)]
}

/// The text of one bullet, or its note. A TextKit 2 text view that grows to fit its content
/// and hands outline-level keys to its handler.
final class RowTextView: NSTextView {
    weak var keyHandler: RowTextViewKeyHandling?
    /// The outline's shared undo history. The view keeps none of its own.
    weak var outlineUndoManager: UndoManager?
    /// Whether this is a note. A note has as many lines as it likes, so Return
    /// and the selection keys work as in any text.
    private(set) var isNote = false
    /// Opens a link that was clicked.
    var openLink: (URL) -> Void = { NSWorkspace.shared.open($0) }
    private var minimumHeight = RowStyle.lineHeight
    /// Whether the Markdown markers show. They do while the caret is here.
    private(set) var showsMarkers = false {
        didSet {
            if showsMarkers != oldValue {
                keyHandler?.rowTextViewDidToggleMarkers(self)
            }
        }
    }

    static func makeNote(
        font: NSFont = RowStyle.noteFont,
        lineHeight: CGFloat = RowStyle.noteLineHeight
    ) -> RowTextView {
        let view = make()
        view.isNote = true
        view.font = font
        view.defaultParagraphStyle = RowStyle.paragraphStyle(lineHeight: lineHeight)
        view.minimumHeight = lineHeight
        view.setAccessibilityLabel("Note")
        return view
    }

    static func make() -> RowTextView {
        let view = RowTextView(usingTextLayoutManager: true)
        view.translatesAutoresizingMaskIntoConstraints = false
        view.drawsBackground = false
        view.isRichText = false
        view.allowsUndo = false
        view.isVerticallyResizable = false
        view.isHorizontallyResizable = false
        view.textContainerInset = .zero
        view.textContainer?.lineFragmentPadding = 0
        view.textContainer?.widthTracksTextView = true
        view.textContainer?.heightTracksTextView = false
        view.font = RowStyle.font
        view.defaultParagraphStyle = RowStyle.paragraphStyle(lineHeight: RowStyle.lineHeight)
        let settings = AppSettings.shared
        view.isAutomaticQuoteSubstitutionEnabled = settings.usesSmartPunctuation
        view.isAutomaticDashSubstitutionEnabled = settings.usesSmartPunctuation
        view.isContinuousSpellCheckingEnabled = settings.checksSpelling
        view.setContentHuggingPriority(.defaultLow, for: .horizontal)
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        // The table holds a row at its last height with a priority of 500.
        // The text has to pull harder than that, or a row whose text gets
        // shorter stays as tall as it was.
        view.setContentHuggingPriority(.defaultHigh, for: .vertical)
        return view
    }

    // MARK: Sizing

    override var intrinsicContentSize: NSSize {
        guard let layoutManager = textLayoutManager else { return super.intrinsicContentSize }
        layoutManager.ensureLayout(for: layoutManager.documentRange)
        let height = max(layoutManager.usageBoundsForTextContainer.height, minimumHeight)
        return NSSize(width: NSView.noIntrinsicMetric, height: ceil(height))
    }

    override func didChangeText() {
        showMarkersIfFocused()
        super.didChangeText()
        invalidateIntrinsicContentSize()

        // Offer existing tags while one is being typed. Not while deleting, and
        // not for the text the completion list itself puts in.
        let length = (string as NSString).length
        let grew = length > lengthBeforeChange
        lengthBeforeChange = length
        if grew, !isInsertingCompletion, let range = tagCompletionRange() {
            offerCompletions(for: range)
        } else {
            endCompletion()
        }
    }

    override func setFrameSize(_ newSize: NSSize) {
        let oldWidth = frame.width
        super.setFrameSize(newSize)
        if oldWidth != newSize.width {
            // The text wraps differently at the new width.
            invalidateIntrinsicContentSize()
        }
    }

    // MARK: Undo

    /// The text view gets no undo manager, so it can never record text edits of
    /// its own next to the outline's snapshots. Undo and redo go to the outline.
    override var undoManager: UndoManager? {
        nil
    }

    @objc func undo(_ sender: Any?) {
        outlineUndoManager?.undo()
    }

    @objc func redo(_ sender: Any?) {
        outlineUndoManager?.redo()
    }

    override func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
        switch item.action {
        case #selector(undo(_:)):
            return outlineUndoManager?.canUndo ?? false
        case #selector(redo(_:)):
            return outlineUndoManager?.canRedo ?? false
        default:
            return super.validateUserInterfaceItem(item)
        }
    }

    // MARK: Focus and paste

    override func becomeFirstResponder() -> Bool {
        let became = super.becomeFirstResponder()
        if became {
            // After a click, `mouseDown` shows the markers once it is over.
            if !isBeingClicked {
                showsMarkers = true
            }
            keyHandler?.rowTextViewDidFocus(self)
        }
        return became
    }

    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned {
            endCompletion()
            cancelShowingMarkers()
            showsMarkers = false
            keyHandler?.rowTextViewDidBlur(self)
        }
        return resigned
    }

    // MARK: Markers

    /// Whether the event being handled is a click in this text.
    private var isBeingClicked: Bool {
        guard let event = NSApp.currentEvent, event.type == .leftMouseDown, event.window === window else { return false }
        return bounds.contains(convert(event.locationInWindow, from: nil))
    }

    @objc private func showMarkersIfFocused() {
        cancelShowingMarkers()
        if window?.firstResponder === self {
            showsMarkers = true
        }
    }

    /// The markers push the text aside. Waiting until a double click can no
    /// longer follow keeps the words where they are for it.
    private func showMarkersAfterClick() {
        guard !showsMarkers else { return }
        perform(#selector(showMarkersIfFocused), with: nil, afterDelay: NSEvent.doubleClickInterval)
    }

    private func cancelShowingMarkers() {
        NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(showMarkersIfFocused), object: nil)
    }

    /// Paste, drop and services all read text through here.
    override func readSelection(from pboard: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
        if !isNote, keyHandler?.rowTextView(self, pasteRowsFrom: pboard) == true {
            return true
        }
        let selection = selectedRange()
        if selection.length > 0, let address = pboard.string(forType: .string),
           let link = OutlineLinks.link(to: address, titled: selection, in: string) {
            // An address pasted over text makes that text a link.
            keyHandler?.rowTextViewBreakTypingRun(self)
            insertText(link, replacementRange: selection)
            keyHandler?.rowTextViewBreakTypingRun(self)
            return true
        }
        if isNote {
            return super.readSelection(from: pboard, type: type)
        }
        if let text = pboard.string(forType: .string),
           text.contains(where: \.isNewline),
           keyHandler?.rowTextView(self, pasteMultiline: text) == true {
            return true
        }
        return super.readSelection(from: pboard, type: type)
    }

    /// Select All takes the row's text first, then every row.
    override func selectAll(_ sender: Any?) {
        let length = (string as NSString).length
        if !isNote, selectedRange().length == length, keyHandler?.rowTextView(self, handle: .selectAllRows) == true {
            return
        }
        super.selectAll(sender)
    }

    // MARK: Tags

    private var lengthBeforeChange = 0
    private var isInsertingCompletion = false
    private static let tagCharacters = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "_-/"))

    /// The `#` and what has been typed after it, when the caret sits at the end of a tag.
    private func tagCompletionRange() -> NSRange? {
        let selection = selectedRange()
        guard selection.length == 0 else { return nil }
        let text = string as NSString
        func isTagCharacter(at index: Int) -> Bool {
            Unicode.Scalar(text.character(at: index)).map(Self.tagCharacters.contains) ?? false
        }
        var start = selection.location
        while start > 0, isTagCharacter(at: start - 1) {
            start -= 1
        }
        let hash = start - 1
        guard hash >= 0, text.character(at: hash) == 35 else { return nil }
        if hash > 0, isTagCharacter(at: hash - 1) || [35, 38].contains(text.character(at: hash - 1)) {
            // "a#b", "##" and "&#" do not start a tag.
            return nil
        }
        return NSRange(location: hash, length: selection.location - hash)
    }

    private func tagCompletions(for range: NSRange) -> [String] {
        completionItems(for: range).map { "#" + $0.name }
    }

    /// The tags that finish the one in `range`, most used first.
    private func completionItems(for range: NSRange) -> [TagCompletionList.Item] {
        let typed = String((string as NSString).substring(with: range).dropFirst())
        let tags = keyHandler?.rowTextViewTagNames(self) ?? []
        let counts = Dictionary(tags.map { ($0.name, $0.count) }, uniquingKeysWith: { first, _ in first })
        return OutlineTags.completions(for: typed, among: tags.map(\.name), limit: 6)
            .map { TagCompletionList.Item(name: $0, count: counts[$0] ?? 0) }
    }

    // MARK: Tag completion

    /// A tag being typed that existing tags could finish. The first of them is
    /// written ahead of the caret as a ghost, and all of them are listed under it.
    private struct Completion {
        var range: NSRange
        var items: [TagCompletionList.Item]
        var selected = 0
        /// Whether an arrow key chose the tag. Until then Return keeps its own
        /// meaning, so a new tag that starts like an old one is never overridden.
        var isPicked = false
    }

    private var completion: Completion? {
        didSet { needsDisplay = true }
    }
    private var completionList: TagCompletionList?
    private var listDelay: DispatchWorkItem?
    private var scrollObserver: NSObjectProtocol?

    private func offerCompletions(for range: NSRange) {
        // Not in the middle of a word, where the rest of it would count as a tag of its own.
        let text = string as NSString
        let end = NSMaxRange(range)
        if end < text.length, Unicode.Scalar(text.character(at: end)).map(Self.tagCharacters.contains) == true {
            return endCompletion()
        }
        let items = completionItems(for: range)
        guard !items.isEmpty else { return endCompletion() }
        let wasOffering = completion != nil
        completion = Completion(range: range, items: items)
        if completionList?.isShown == true {
            showCompletionList()
        } else if !wasOffering {
            // A quick Tab takes the ghost before the list ever shows.
            let delay = DispatchWorkItem { [weak self] in self?.showCompletionList() }
            listDelay = delay
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: delay)
            if let clipView = outlineScrollView?.contentView {
                clipView.postsBoundsChangedNotifications = true
                scrollObserver = NotificationCenter.default.addObserver(
                    forName: NSView.boundsDidChangeNotification, object: clipView, queue: .main
                ) { [weak self] _ in
                    MainActor.assumeIsolated { self?.endCompletion() }
                }
            }
        }
    }

    /// The scroll view the row scrolls in, which is not the text view's own.
    private var outlineScrollView: NSScrollView? {
        var view = superview
        while let current = view {
            if let scrollView = current as? NSScrollView, scrollView.documentView !== self {
                return scrollView
            }
            view = current.superview
        }
        return nil
    }

    private func showCompletionList() {
        guard let completion, let window, let frame = segmentFrame(of: completion.range) else { return }
        let list = completionList ?? TagCompletionList()
        completionList = list
        list.onPick = { [weak self] index in self?.acceptCompletion(at: index) }
        list.update(items: completion.items, selected: completion.selected, typed: completion.range.length - 1)
        // Under the line, with the "#" of each name under the one typed.
        let corner = convert(NSPoint(x: frame.minX - 12, y: frame.maxY + 4), to: nil)
        list.show(at: window.convertPoint(toScreen: corner), over: window)
    }

    func endCompletion() {
        listDelay?.cancel()
        listDelay = nil
        if let scrollObserver {
            NotificationCenter.default.removeObserver(scrollObserver)
            self.scrollObserver = nil
        }
        completionList?.hide()
        if completion != nil {
            completion = nil
        }
    }

    private func acceptCompletion(at index: Int? = nil) {
        guard let completion, completion.items.indices.contains(index ?? completion.selected) else { return }
        let name = completion.items[index ?? completion.selected].name
        endCompletion()
        isInsertingCompletion = true
        defer { isInsertingCompletion = false }
        insertText("#" + name, replacementRange: completion.range)
    }

    /// The keys that belong to the tag on offer. Returns whether the key was one.
    private func handleCompletionKey(_ event: NSEvent) -> Bool {
        guard var current = completion, !hasMarkedText() else { return false }
        guard event.modifierFlags.intersection([.command, .shift, .option, .control]).isEmpty else { return false }
        switch event.keyCode {
        case 125, 126:
            let step = event.keyCode == 125 ? 1 : -1
            // Before the list shows, the first arrow picks the tag that is already ghosted.
            if current.isPicked || completionList?.isShown == true {
                current.selected = (current.selected + step + current.items.count) % current.items.count
            }
            current.isPicked = true
            completion = current
            listDelay?.cancel()
            showCompletionList()
            return true
        case 48:
            acceptCompletion()
            return true
        case 124:
            guard ghost != nil else { return false }
            acceptCompletion()
            return true
        case 36, 76:
            guard current.isPicked else {
                endCompletion()
                return false
            }
            acceptCompletion()
            return true
        case 53:
            endCompletion()
            return true
        default:
            return false
        }
    }

    override func setSelectedRanges(_ ranges: [NSValue], affinity: NSSelectionAffinity, stillSelecting: Bool) {
        super.setSelectedRanges(ranges, affinity: affinity, stillSelecting: stillSelecting)
        // Typing moves the caret too, but leaves it in the same tag.
        if let completion, tagCompletionRange()?.location != completion.range.location {
            endCompletion()
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            endCompletion()
        }
    }

    /// Where `range` is drawn, in the view. The last line of it, if it wraps.
    private func segmentFrame(of range: NSRange) -> NSRect? {
        guard let layoutManager = textLayoutManager,
              let from = layoutManager.location(layoutManager.documentRange.location, offsetBy: range.location),
              let to = layoutManager.location(from, offsetBy: range.length),
              let textRange = NSTextRange(location: from, end: to) else { return nil }
        var found: NSRect?
        layoutManager.enumerateTextSegments(in: textRange, type: .standard) { _, frame, _, _ in
            found = frame
            return true
        }
        return found?.offsetBy(dx: textContainerOrigin.x, dy: textContainerOrigin.y)
    }

    /// The rest of the tag on offer and where it starts, when nothing follows
    /// the caret on its line that the ghost would cover.
    private var ghost: (text: String, frame: NSRect)? {
        guard let completion, completion.items.indices.contains(completion.selected) else { return nil }
        let text = string as NSString
        let end = NSMaxRange(completion.range)
        guard end == text.length || text.character(at: end) == 10 else { return nil }
        let rest = String(completion.items[completion.selected].name.dropFirst(completion.range.length - 1))
        guard !rest.isEmpty, let frame = segmentFrame(of: completion.range) else { return nil }
        return (rest, frame)
    }

    private func drawGhost() {
        guard let ghost else { return }
        var attributes = typingAttributes
        attributes[.foregroundColor] = NSColor.labelColor.withAlphaComponent(0.36)
        attributes[.strikethroughStyle] = nil
        attributes[.backgroundColor] = nil
        let rest = NSAttributedString(string: ghost.text, attributes: attributes)
        rest.draw(at: NSPoint(x: ghost.frame.maxX, y: ghost.frame.minY))

        // The key that takes it.
        let key = NSAttributedString(string: "⇥", attributes: [
            .font: NSFont.systemFont(ofSize: 10), .foregroundColor: NSColor.secondaryLabelColor,
        ])
        let keySize = key.size()
        let cap = NSRect(
            x: ghost.frame.maxX + ceil(rest.size().width) + 6, y: ghost.frame.midY - 8, width: keySize.width + 10, height: 16
        )
        guard cap.maxX <= bounds.maxX else { return }
        let outline = NSBezierPath(roundedRect: cap.insetBy(dx: 0.5, dy: 0.5), xRadius: 4, yRadius: 4)
        NSColor.separatorColor.setStroke()
        outline.stroke()
        key.draw(at: NSPoint(x: cap.midX - keySize.width / 2, y: cap.midY - keySize.height / 2))
    }

    override var rangeForUserCompletion: NSRange {
        tagCompletionRange() ?? super.rangeForUserCompletion
    }

    override func completions(
        forPartialWordRange charRange: NSRange,
        indexOfSelectedItem index: UnsafeMutablePointer<Int>
    ) -> [String]? {
        guard charRange == tagCompletionRange() else {
            return super.completions(forPartialWordRange: charRange, indexOfSelectedItem: index)
        }
        // Nothing is chosen until an arrow key picks one, so typing a new tag
        // that starts like an old one is never overridden.
        index.pointee = -1
        return tagCompletions(for: charRange)
    }

    override func insertCompletion(
        _ word: String,
        forPartialWordRange charRange: NSRange,
        movement: Int,
        isFinal flag: Bool
    ) {
        isInsertingCompletion = true
        defer { isInsertingCompletion = false }
        super.insertCompletion(word, forPartialWordRange: charRange, movement: movement, isFinal: flag)
    }

    /// A plain click on a tag filters by it, and one on a link opens it,
    /// instead of placing the caret.
    override func mouseDown(with event: NSEvent) {
        endCompletion()
        cancelShowingMarkers()
        defer { showMarkersAfterClick() }
        let modifiers = event.modifierFlags.intersection([.command, .shift, .option, .control])
        if event.clickCount == 1, modifiers.isEmpty,
           let name = tag(at: convert(event.locationInWindow, from: nil)) {
            keyHandler?.rowTextView(self, didClickTag: name)
            return
        }
        if event.clickCount == 1, modifiers.isEmpty || modifiers == .command,
           let url = link(at: convert(event.locationInWindow, from: nil)), isClick(event) {
            openLink(url)
            return
        }
        if isNote {
            super.mouseDown(with: event)
            return
        }
        if modifiers == .shift, keyHandler?.rowTextViewExtendSelection(self) == true {
            return
        }
        let index = characterIndexForInsertion(at: convert(event.locationInWindow, from: nil))
        let selection = selectedRange()
        guard event.clickCount == 1, modifiers.isEmpty,
              !(selection.length > 0 && NSLocationInRange(index, selection)) else {
            // Selected text is dragged as text.
            super.mouseDown(with: event)
            return
        }
        // The text view follows the mouse itself until it is let go, so look
        // from the side whether it has left for another row.
        let timer = Timer(timeInterval: 1 / 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let window = self.window else { return }
                self.keyHandler?.rowTextView(self, dragSelectingTo: window.mouseLocationOutsideOfEventStream)
            }
        }
        RunLoop.main.add(timer, forMode: .eventTracking)
        super.mouseDown(with: event)
        timer.invalidate()
        if let last = NSApp.currentEvent, last.type == .leftMouseUp {
            keyHandler?.rowTextView(self, dragSelectingTo: last.locationInWindow)
        }
        keyHandler?.rowTextViewDidEndDragSelecting(self)
    }

    /// Follows the mouse until it is let go. A drag that starts on a link
    /// selects text as it does anywhere else.
    private func isClick(_ event: NSEvent) -> Bool {
        let start = event.locationInWindow
        while let next = window?.nextEvent(matching: [.leftMouseUp, .leftMouseDragged]) {
            if next.type == .leftMouseUp {
                return true
            }
            if hypot(next.locationInWindow.x - start.x, next.locationInWindow.y - start.y) > 3 {
                return false
            }
        }
        return false
    }

    /// The link whose title, or whose address if it stands on its own, is at
    /// `point`. The dimmed address after a title takes the caret, to edit it.
    private func link(at point: NSPoint) -> URL? {
        guard let layoutManager = textLayoutManager else { return nil }
        let place = NSPoint(x: point.x - textContainerOrigin.x, y: point.y - textContainerOrigin.y)
        let start = layoutManager.documentRange.location
        for span in InlineMarkdown.spans(in: string) {
            guard let url = span.url,
                  let from = layoutManager.location(start, offsetBy: span.content.location),
                  let to = layoutManager.location(from, offsetBy: span.content.length),
                  let range = NSTextRange(location: from, end: to) else { continue }
            var isHit = false
            // A link can go on over several lines.
            layoutManager.enumerateTextSegments(in: range, type: .standard) { _, frame, _, _ in
                isHit = frame.contains(place)
                return !isHit
            }
            if isHit {
                return url
            }
        }
        return nil
    }

    // MARK: Tag chips

    override func draw(_ dirtyRect: NSRect) {
        drawCodeBackgrounds()
        drawTagChips()
        drawSearchMatches()
        super.draw(dirtyRect)
        drawGhost()
    }

    /// A tinted chip behind each tag, which says it can be clicked. It reaches
    /// a little into the space on each side, so the text does not move for it.
    private func drawTagChips() {
        guard string.contains("#"), let layoutManager = textLayoutManager else { return }
        let start = layoutManager.documentRange.location
        let origin = textContainerOrigin
        for tag in OutlineTags.tags(in: string) {
            // Deeper under the pointer, to say a click filters by it.
            NSColor.controlAccentColor.withAlphaComponent(tag.range.location == hoveredTag ? 0.18 : 0.12).setFill()
            guard let from = layoutManager.location(start, offsetBy: tag.range.location),
                  let to = layoutManager.location(from, offsetBy: tag.range.length),
                  let range = NSTextRange(location: from, end: to) else { continue }
            layoutManager.enumerateTextSegments(in: range, type: .standard) { _, frame, _, _ in
                let chip = frame.offsetBy(dx: origin.x, dy: origin.y).insetBy(dx: -3, dy: 1)
                NSBezierPath(roundedRect: chip, xRadius: chip.height / 2, yRadius: chip.height / 2).fill()
                return true
            }
        }
    }

    /// Each line of the text: where it starts and ends, and the baseline the
    /// layout gave it, which is where its letters would sit if nothing raised them.
    func lineBaselines() -> [(minX: CGFloat, maxX: CGFloat, y: CGFloat)] {
        guard let layoutManager = textLayoutManager else { return [] }
        let origin = textContainerOrigin
        var lines: [(minX: CGFloat, maxX: CGFloat, y: CGFloat)] = []
        layoutManager.enumerateTextLayoutFragments(from: layoutManager.documentRange.location, options: [.ensuresLayout]) { fragment in
            let frame = fragment.layoutFragmentFrame
            for line in fragment.textLineFragments where line.typographicBounds.width > 0 {
                let bounds = line.typographicBounds
                lines.append((
                    origin.x + frame.minX + bounds.minX,
                    origin.x + frame.minX + bounds.maxX,
                    origin.y + frame.minY + bounds.minY + line.glyphOrigin.y
                ))
            }
            return true
        }
        return lines
    }

    /// The highlight behind text a search matched, with rounded corners.
    private func drawSearchMatches() {
        guard let storage = textStorage, let layoutManager = textLayoutManager else { return }
        let start = layoutManager.documentRange.location
        let origin = textContainerOrigin
        RowStyle.matchFill.setFill()
        storage.enumerateAttribute(RowStyle.searchMatch, in: NSRange(location: 0, length: storage.length)) { value, matched, _ in
            guard value != nil,
                  let from = layoutManager.location(start, offsetBy: matched.location),
                  let to = layoutManager.location(from, offsetBy: matched.length),
                  let range = NSTextRange(location: from, end: to) else { return }
            layoutManager.enumerateTextSegments(in: range, type: .standard) { _, frame, _, _ in
                let back = frame.offsetBy(dx: origin.x, dy: origin.y).insetBy(dx: 0, dy: 1)
                NSBezierPath(roundedRect: back, xRadius: 3, yRadius: 3).fill()
                return true
            }
        }
    }

    /// A tinted background behind inline code. With the markers hidden it
    /// fills the room they leave on each side.
    private func drawCodeBackgrounds() {
        guard string.contains("`"), let layoutManager = textLayoutManager else { return }
        let start = layoutManager.documentRange.location
        let origin = textContainerOrigin
        RowStyle.chip.setFill()
        for span in InlineMarkdown.spans(in: string) where span.style == .code {
            let covered = showsMarkers ? span.range : span.content
            guard let from = layoutManager.location(start, offsetBy: covered.location),
                  let to = layoutManager.location(from, offsetBy: covered.length),
                  let range = NSTextRange(location: from, end: to) else { continue }
            let reach = showsMarkers ? 2 : RowStyle.codePadding
            layoutManager.enumerateTextSegments(in: range, type: .standard) { _, frame, _, _ in
                let back = frame.offsetBy(dx: origin.x, dy: origin.y).insetBy(dx: -reach, dy: 2)
                NSBezierPath(roundedRect: back, xRadius: 3, yRadius: 3).fill()
                return true
            }
        }
    }

    /// Where the tag under the pointer starts.
    private var hoveredTag: Int? {
        didSet {
            if hoveredTag != oldValue {
                needsDisplay = true
            }
        }
    }
    private var tagHoverArea: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tagHoverArea {
            removeTrackingArea(tagHoverArea)
        }
        let area = NSTrackingArea(
            rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self
        )
        addTrackingArea(area)
        tagHoverArea = area
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        hoveredTag = tagMatch(at: convert(event.locationInWindow, from: nil))?.location
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        hoveredTag = nil
    }

    private func tag(at point: NSPoint) -> String? {
        tagMatch(at: point)?.name
    }

    private func tagMatch(at point: NSPoint) -> (name: String, location: Int)? {
        guard let window, string.contains("#") else { return nil }
        let index = characterIndexForInsertion(at: point)
        for tag in OutlineTags.tags(in: string)
        where index >= tag.range.location && index <= NSMaxRange(tag.range) {
            // The nearest caret position can belong to a tag the click only came close to.
            let onScreen = firstRect(forCharacterRange: tag.range, actualRange: nil)
            guard onScreen.width > 0 else { continue }
            let rect = convert(window.convertFromScreen(onScreen), from: nil)
            if rect.insetBy(dx: -1, dy: -2).contains(point) {
                return (tag.name, tag.range.location)
            }
        }
        return nil
    }

    // MARK: Keys

    override func doCommand(by selector: Selector) {
        if let command = rowCommand(for: selector), keyHandler?.rowTextView(self, handle: command) == true {
            return
        }
        super.doCommand(by: selector)
    }

    override func keyDown(with event: NSEvent) {
        if handleCompletionKey(event) {
            return
        }
        showMarkersIfFocused()
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        var command: RowCommand?
        if flags == [.command, .shift], event.keyCode == 126 {
            command = .moveUp
        } else if flags == [.command, .shift], event.keyCode == 125 {
            command = .moveDown
        } else if flags == [.shift], [36, 76].contains(event.keyCode), !hasMarkedText() {
            command = .toggleNote
        } else if flags == [.command], event.keyCode == 36 {
            command = .toggleCompleted
        } else if flags == [.command, .option], event.keyCode == 123 {
            command = .collapse
        } else if flags == [.command, .option], event.keyCode == 124 {
            command = .expand
        } else if flags == [.command, .shift], event.keyCode == 51 {
            command = .deleteRow
        } else if flags == [.command], event.charactersIgnoringModifiers == "]" {
            command = .zoomIn
        } else if flags == [.command], event.charactersIgnoringModifiers == "[" {
            command = .zoomOut
        }
        if let command, keyHandler?.rowTextView(self, handle: command) == true {
            return
        }
        super.keyDown(with: event)
    }

    private func rowCommand(for selector: Selector) -> RowCommand? {
        if isNote {
            return noteCommand(for: selector)
        }
        switch selector {
        case #selector(insertNewline(_:)):
            return .split
        case #selector(insertTab(_:)):
            return .indent
        case #selector(insertBacktab(_:)):
            return .outdent
        case #selector(deleteBackward(_:)):
            return selectedRange() == NSRange(location: 0, length: 0) ? .mergeBackward : nil
        case #selector(moveUpAndModifySelection(_:)):
            return caretLine().isFirst ? .selectRow : nil
        case #selector(moveDownAndModifySelection(_:)):
            return caretLine(atEnd: true).isLast ? .selectRow : nil
        case #selector(cancelOperation(_:)), #selector(complete(_:)):
            return .cancel
        case #selector(moveUp(_:)):
            return caretLine().isFirst ? .focusPrevious : nil
        case #selector(moveDown(_:)):
            return caretLine().isLast ? .focusNext : nil
        default:
            return nil
        }
    }

    private func noteCommand(for selector: Selector) -> RowCommand? {
        switch selector {
        case #selector(insertTab(_:)):
            return .indent
        case #selector(insertBacktab(_:)):
            return .outdent
        case #selector(deleteBackward(_:)):
            // Out of an empty note, back to the row's text.
            return string.isEmpty ? .mergeBackward : nil
        case #selector(cancelOperation(_:)), #selector(complete(_:)):
            return .toggleNote
        case #selector(moveUp(_:)):
            return caretLine().isFirst ? .focusPrevious : nil
        case #selector(moveDown(_:)):
            return caretLine().isLast ? .focusNext : nil
        default:
            return nil
        }
    }

    /// Whether the caret sits on the first or last wrapped line of the row.
    /// With text selected, `atEnd` asks about the end of it, not the start.
    private func caretLine(atEnd: Bool = false) -> (isFirst: Bool, isLast: Bool) {
        guard let layoutManager = textLayoutManager else { return (true, true) }
        let start = layoutManager.documentRange.location
        var lines: [NSRange] = []
        layoutManager.enumerateTextLayoutFragments(from: start, options: [.ensuresLayout]) { fragment in
            let base = layoutManager.offset(from: start, to: fragment.rangeInElement.location)
            for line in fragment.textLineFragments {
                lines.append(NSRange(location: base + line.characterRange.location, length: line.characterRange.length))
            }
            return true
        }
        guard lines.count > 1 else { return (true, true) }
        let caret = atEnd ? NSMaxRange(selectedRange()) : selectedRange().location
        let index = lines.lastIndex { caret >= $0.location } ?? 0
        return (index == 0, index == lines.count - 1)
    }
}
