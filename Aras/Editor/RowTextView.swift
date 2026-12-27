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
    /// Every tag in the outline without its `#`, most used first.
    func rowTextViewTagNames(_ view: RowTextView) -> [String]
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
        view.isAutomaticQuoteSubstitutionEnabled = false
        view.isAutomaticDashSubstitutionEnabled = false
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
        if grew, !isInsertingCompletion, let range = tagCompletionRange(), !tagCompletions(for: range).isEmpty {
            complete(nil)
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
        let typed = String((string as NSString).substring(with: range).dropFirst())
        let names = keyHandler?.rowTextViewTagNames(self) ?? []
        return OutlineTags.completions(for: typed, among: names).map { "#" + $0 }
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

    private func tag(at point: NSPoint) -> String? {
        guard let window, string.contains("#") else { return nil }
        let index = characterIndexForInsertion(at: point)
        for tag in OutlineTags.tags(in: string)
        where index >= tag.range.location && index <= NSMaxRange(tag.range) {
            // The nearest caret position can belong to a tag the click only came close to.
            let onScreen = firstRect(forCharacterRange: tag.range, actualRange: nil)
            guard onScreen.width > 0 else { continue }
            let rect = convert(window.convertFromScreen(onScreen), from: nil)
            if rect.insetBy(dx: -1, dy: -2).contains(point) {
                return tag.name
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
