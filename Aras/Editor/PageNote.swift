import AppKit
import OutlineCore
import SwiftUI

/// The whole note of the bullet the window is zoomed into, under its title.
/// It is as tall as its text, and scrolls with the page.
struct PageNote: NSViewRepresentable {
    let store: OutlineStore
    let id: UUID
    let note: String
    /// Whether the pointer is on the page's header, which is when an empty note offers itself.
    var isHeaderHovered = false
    /// Told when the caret comes into the note and when it leaves.
    var onFocusChange: (Bool) -> Void = { _ in }

    func makeCoordinator() -> PageNoteController {
        PageNoteController(store: store)
    }

    func makeNSView(context: Context) -> NSScrollView {
        context.coordinator.scrollView
    }

    func updateNSView(_ nsView: NSScrollView, context: Context) {
        context.coordinator.show(note, of: id)
        context.coordinator.isHeaderHovered = isHeaderHovered
        context.coordinator.onFocusChange = onFocusChange
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSScrollView, context: Context) -> CGSize? {
        let width = proposal.replacingUnspecifiedDimensions(by: CGSize(width: 570, height: 0)).width
        guard width > 0, width.isFinite else { return nil }
        return CGSize(width: width, height: context.coordinator.height(forWidth: width))
    }
}

/// Holds the note without scrolling it: the wheel moves the page it is on.
private final class PassiveScrollView: NSScrollView {
    override func scrollWheel(with event: NSEvent) {
        nextResponder?.scrollWheel(with: event)
    }
}

@MainActor
final class PageNoteController: NSObject, NSTextViewDelegate, RowTextViewKeyHandling {
    let scrollView: NSScrollView = PassiveScrollView()
    let textView = RowTextView.makeNote(font: RowStyle.font, lineHeight: RowStyle.pageNoteLineHeight)
    private let store: OutlineStore
    private let placeholder = NSTextField(labelWithString: "Add a note")
    private var id: UUID?
    private var isFocused = false {
        didSet {
            if isFocused != oldValue {
                onFocusChange(isFocused)
            }
        }
    }
    var onFocusChange: (Bool) -> Void = { _ in }
    var isHeaderHovered = false {
        didSet {
            if isHeaderHovered != oldValue {
                showPlaceholder(animated: true)
            }
        }
    }

    /// "Add a note" stays out of the way until the pointer is on the header or
    /// the caret is in the empty note.
    private func showPlaceholder(animated: Bool) {
        placeholder.isHidden = !textView.string.isEmpty
        let alpha: CGFloat = isHeaderHovered || isFocused ? 1 : 0
        if animated, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.12
                placeholder.animator().alphaValue = alpha
            }
        } else {
            placeholder.alphaValue = alpha
        }
    }

    init(store: OutlineStore) {
        self.store = store
        super.init()

        textView.translatesAutoresizingMaskIntoConstraints = true
        textView.isVerticallyResizable = true
        textView.autoresizingMask = [.width]
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        textView.delegate = self
        textView.keyHandler = self
        textView.outlineUndoManager = store.undoManager

        placeholder.font = RowStyle.font
        placeholder.textColor = .placeholderTextColor
        placeholder.setAccessibilityElement(false)
        placeholder.sizeToFit()
        // A label's text starts 2 points in from its edge.
        placeholder.setFrameOrigin(NSPoint(x: -2, y: floor((RowStyle.pageNoteLineHeight - placeholder.frame.height) / 2)))
        placeholder.alphaValue = 0
        textView.addSubview(placeholder)

        scrollView.documentView = textView
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = false

        store.focusPageNote = { [weak self] caret in
            // After undo the note is only up to date once SwiftUI has been by.
            DispatchQueue.main.async { self?.focus(caret: caret) }
        }
        store.pageNoteCaret = { [weak self] in
            guard let self, let window = textView.window, window.firstResponder === textView else { return nil }
            return textView.selectedRange().location
        }
    }

    func show(_ note: String, of id: UUID) {
        let isOther = id != self.id
        self.id = id
        if textView.string != note {
            let caret = textView.selectedRange().location
            textView.string = note
            textView.setSelectedRange(NSRange(location: isOther ? 0 : min(caret, note.utf16.count), length: 0))
            restyle()
        }
        if isOther {
            textView.scroll(.zero)
        }
        showPlaceholder(animated: false)
    }

    func height(forWidth width: CGFloat) -> CGFloat {
        if textView.frame.width != width {
            textView.setFrameSize(NSSize(width: width, height: textView.frame.height))
        }
        // SwiftUI also asks about widths it does not go on to use, so the text
        // goes back to the width it is shown at.
        defer {
            let shown = scrollView.contentSize.width
            if shown > 0, textView.frame.width != shown {
                textView.setFrameSize(NSSize(width: shown, height: textView.frame.height))
            }
        }
        return textView.intrinsicContentSize.height
    }

    private func focus(caret: Int) {
        textView.window?.makeFirstResponder(textView)
        let length = (textView.string as NSString).length
        textView.setSelectedRange(NSRange(location: min(max(caret, 0), length), length: 0))
        textView.scrollRangeToVisible(textView.selectedRange())
    }

    private func restyle() {
        guard let storage = textView.textStorage else { return }
        RowStyle.applyNote(
            to: storage,
            font: RowStyle.font,
            lineHeight: RowStyle.pageNoteLineHeight,
            color: RowStyle.secondaryText,
            showsMarkers: textView.showsMarkers
        )
        textView.typingAttributes = RowStyle.noteAttributes(
            font: RowStyle.font, lineHeight: RowStyle.pageNoteLineHeight, color: RowStyle.secondaryText
        )
    }

    // MARK: NSTextViewDelegate

    func textDidChange(_ notification: Notification) {
        guard let id else { return }
        restyle()
        let note = textView.string
        showPlaceholder(animated: false)
        store.update(undo: .typing(id)) { $0.setNote(note, for: id) }
    }

    // MARK: RowTextViewKeyHandling

    func rowTextView(_ view: RowTextView, handle command: RowCommand) -> Bool {
        switch command {
        case .toggleNote, .focusNext:
            store.leavePageNote?()
            return true
        case .zoomOut:
            store.perform(.zoomOut)
            return true
        case .indent, .outdent, .mergeBackward:
            // About a row in the list, and this one is not in it.
            return true
        default:
            return false
        }
    }

    func rowTextViewDidFocus(_ view: RowTextView) {
        store.breakTypingRun()
        isFocused = true
        showPlaceholder(animated: true)
    }

    func rowTextViewBreakTypingRun(_ view: RowTextView) {
        store.breakTypingRun()
    }

    func rowTextViewDidBlur(_ view: RowTextView) {
        isFocused = false
        showPlaceholder(animated: true)
    }

    func rowTextViewDidToggleMarkers(_ view: RowTextView) {
        restyle()
        // The note may take more or fewer lines now.
        scrollView.invalidateIntrinsicContentSize()
    }

    func rowTextView(_ view: RowTextView, didClickTag name: String) {
        store.toggleTagSearch(name)
    }

    func rowTextViewTagNames(_ view: RowTextView) -> [(name: String, count: Int)] {
        store.tagCounts(root: nil)
    }

    // Whole rows are not pasted into or selected from a note.
    func rowTextView(_ view: RowTextView, pasteMultiline text: String) -> Bool { false }
    func rowTextView(_ view: RowTextView, pasteRowsFrom pasteboard: NSPasteboard) -> Bool { false }
    func rowTextViewExtendSelection(_ view: RowTextView) -> Bool { false }
    func rowTextView(_ view: RowTextView, dragSelectingTo point: NSPoint) {}
    func rowTextViewDidEndDragSelecting(_ view: RowTextView) {}
}
