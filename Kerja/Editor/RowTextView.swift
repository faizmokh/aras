import AppKit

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
}

@MainActor
protocol RowTextViewKeyHandling: AnyObject {
    /// Returns whether the command was handled. If not, the text view does its default.
    func rowTextView(_ view: RowTextView, handle command: RowCommand) -> Bool
}

/// The text of one bullet. A TextKit 2 text view that grows to fit its content
/// and hands outline-level keys to its handler.
final class RowTextView: NSTextView {
    weak var keyHandler: RowTextViewKeyHandling?

    static func make() -> RowTextView {
        let view = RowTextView(usingTextLayoutManager: true)
        view.translatesAutoresizingMaskIntoConstraints = false
        view.drawsBackground = false
        view.isRichText = false
        view.allowsUndo = true
        view.isVerticallyResizable = false
        view.isHorizontallyResizable = false
        view.textContainerInset = .zero
        view.textContainer?.lineFragmentPadding = 0
        view.textContainer?.widthTracksTextView = true
        view.textContainer?.heightTracksTextView = false
        view.font = RowStyle.font
        view.isAutomaticQuoteSubstitutionEnabled = false
        view.isAutomaticDashSubstitutionEnabled = false
        view.setContentHuggingPriority(.defaultLow, for: .horizontal)
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return view
    }

    // MARK: Sizing

    override var intrinsicContentSize: NSSize {
        guard let layoutManager = textLayoutManager else { return super.intrinsicContentSize }
        layoutManager.ensureLayout(for: layoutManager.documentRange)
        let height = max(layoutManager.usageBoundsForTextContainer.height, RowStyle.lineHeight)
        return NSSize(width: NSView.noIntrinsicMetric, height: ceil(height))
    }

    override func didChangeText() {
        super.didChangeText()
        invalidateIntrinsicContentSize()
    }

    override func setFrameSize(_ newSize: NSSize) {
        let oldWidth = frame.width
        super.setFrameSize(newSize)
        if oldWidth != newSize.width {
            // The text wraps differently at the new width.
            invalidateIntrinsicContentSize()
        }
    }

    // MARK: Keys

    override func doCommand(by selector: Selector) {
        if let command = rowCommand(for: selector), keyHandler?.rowTextView(self, handle: command) == true {
            return
        }
        super.doCommand(by: selector)
    }

    override func keyDown(with event: NSEvent) {
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        var command: RowCommand?
        if flags == [.command, .shift], event.keyCode == 126 {
            command = .moveUp
        } else if flags == [.command, .shift], event.keyCode == 125 {
            command = .moveDown
        } else if flags == [.command], event.keyCode == 36 {
            command = .toggleCompleted
        }
        if let command, keyHandler?.rowTextView(self, handle: command) == true {
            return
        }
        super.keyDown(with: event)
    }

    private func rowCommand(for selector: Selector) -> RowCommand? {
        switch selector {
        case #selector(insertNewline(_:)):
            return .split
        case #selector(insertTab(_:)):
            return .indent
        case #selector(insertBacktab(_:)):
            return .outdent
        case #selector(deleteBackward(_:)):
            return selectedRange() == NSRange(location: 0, length: 0) ? .mergeBackward : nil
        case #selector(moveUp(_:)):
            return caretLine().isFirst ? .focusPrevious : nil
        case #selector(moveDown(_:)):
            return caretLine().isLast ? .focusNext : nil
        default:
            return nil
        }
    }

    /// Whether the caret sits on the first or last wrapped line of the row.
    private func caretLine() -> (isFirst: Bool, isLast: Bool) {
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
        let caret = selectedRange().location
        let index = lines.lastIndex { caret >= $0.location } ?? 0
        return (index == 0, index == lines.count - 1)
    }
}
