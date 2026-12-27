import AppKit

extension NSPasteboard.PasteboardType {
    /// Whole rows with everything in them, as `OutlineFile` writes them.
    static let outlineRows = NSPasteboard.PasteboardType("com.faizmokh.aras.rows")
    /// Marks a drag of rows inside the outline. Text views do not take it, so
    /// rows are dropped between rows and never into their text.
    static let outlineRowDrag = NSPasteboard.PasteboardType("com.faizmokh.aras.row-drag")
}

/// What the table hands on while whole rows are selected and it has the keyboard.
@MainActor
protocol OutlineTableViewHandling: AnyObject {
    var hasRowSelection: Bool { get }
    var canPasteRows: Bool { get }
    func perform(_ command: RowSelectionCommand)
    /// Dragged rows are no longer over the table.
    func dragExited()
    func dragEnded()
}

enum RowSelectionCommand {
    case extendUp
    case extendDown
    case selectAll
    /// Leaves the selection for the row above, below, or the one it reaches.
    case leaveUp
    case leaveDown
    case leaveAtStart
    case leaveAtEnd
    case clear
    case copy
    case cut
    case paste
    case row(RowCommand)
}

/// Lets a click put the caret straight into a row's text view. A plain table
/// view holds back first responder from text in rows that are not selected.
/// While whole rows are selected it takes the keyboard in place of a text view.
final class OutlineTableView: NSTableView {
    weak var outlineUndoManager: UndoManager?
    weak var handler: OutlineTableViewHandling?

    /// Where dragged rows would land.
    private let dropLine = DropLineView()

    override var undoManager: UndoManager? {
        outlineUndoManager ?? super.undoManager
    }

    override func validateProposedFirstResponder(_ responder: NSResponder, for event: NSEvent?) -> Bool {
        true
    }

    override func mouseDown(with event: NSEvent) {
        // A click beside the text.
        handler?.perform(.clear)
        super.mouseDown(with: event)
    }

    // MARK: Keys

    override func keyDown(with event: NSEvent) {
        if handler?.hasRowSelection == true {
            interpretKeyEvents([event])
        } else {
            super.keyDown(with: event)
        }
    }

    override func insertText(_ insertString: Any) {
        // Typing does not replace selected rows.
    }

    override func doCommand(by selector: Selector) {
        guard handler?.hasRowSelection == true, let command = Self.command(for: selector) else {
            super.doCommand(by: selector)
            return
        }
        handler?.perform(command)
    }

    private static func command(for selector: Selector) -> RowSelectionCommand? {
        switch selector {
        case #selector(moveUpAndModifySelection(_:)): .extendUp
        case #selector(moveDownAndModifySelection(_:)): .extendDown
        case #selector(moveUp(_:)): .leaveUp
        case #selector(moveDown(_:)): .leaveDown
        case #selector(moveLeft(_:)): .leaveAtStart
        case #selector(moveRight(_:)), #selector(insertNewline(_:)), #selector(cancelOperation(_:)): .leaveAtEnd
        case #selector(deleteBackward(_:)), #selector(deleteForward(_:)): .row(.deleteRow)
        case #selector(insertTab(_:)): .row(.indent)
        case #selector(insertBacktab(_:)): .row(.outdent)
        default: nil
        }
    }

    // MARK: Edit menu

    @objc func copy(_ sender: Any?) { handler?.perform(.copy) }
    @objc func cut(_ sender: Any?) { handler?.perform(.cut) }
    @objc func paste(_ sender: Any?) { handler?.perform(.paste) }
    @objc func delete(_ sender: Any?) { handler?.perform(.row(.deleteRow)) }
    override func selectAll(_ sender: Any?) { handler?.perform(.selectAll) }

    override func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
        switch item.action {
        case #selector(copy(_:)), #selector(cut(_:)), #selector(delete(_:)):
            return handler?.hasRowSelection ?? false
        case #selector(paste(_:)):
            return handler?.canPasteRows ?? false
        case #selector(selectAll(_:)):
            return numberOfRows > 0
        default:
            return super.validateUserInterfaceItem(item)
        }
    }

    // MARK: Dragging rows

    func showDropLine(from x: CGFloat, to end: CGFloat, y: CGFloat, label: String) {
        dropLine.label = label
        // At the very top or bottom the label has to stay inside the table.
        let top = min(max(y - DropLineView.height / 2, 0), max(bounds.height - DropLineView.height, 0))
        dropLine.lineY = min(max(y - top, 3), DropLineView.height - 3)
        dropLine.frame = NSRect(x: x - 3, y: top, width: max(end - x + 3, 80), height: DropLineView.height)
        if dropLine.superview == nil {
            addSubview(dropLine)
        }
    }

    func hideDropLine() {
        dropLine.removeFromSuperview()
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) {
        super.draggingExited(sender)
        handler?.dragExited()
    }

    override func draggingSession(
        _ session: NSDraggingSession,
        sourceOperationMaskFor context: NSDraggingContext
    ) -> NSDragOperation {
        context == .withinApplication ? .move : []
    }

    override func draggingSession(
        _ session: NSDraggingSession,
        endedAt screenPoint: NSPoint,
        operation: NSDragOperation
    ) {
        super.draggingSession(session, endedAt: screenPoint, operation: operation)
        handler?.dragEnded()
    }
}

/// A line with a dot at its start, at the level the rows would have, and at
/// its end the name of the row they would go under.
private final class DropLineView: NSView {
    static let height: CGFloat = 20

    var label = "" { didSet { if label != oldValue { needsDisplay = true } } }
    var lineY: CGFloat = 10 { didSet { if lineY != oldValue { needsDisplay = true } } }

    override var isFlipped: Bool { true }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        let text = NSAttributedString(string: label, attributes: [
            .font: NSFont.systemFont(ofSize: 11, weight: .medium),
            .foregroundColor: NSColor.white,
            .paragraphStyle: paragraph,
        ])
        let side = text.size()
        let width = min(ceil(side.width) + 14, min(220, bounds.width - 24))
        let tag = NSRect(x: bounds.width - width, y: 1, width: width, height: bounds.height - 2)

        NSColor.controlAccentColor.setFill()
        NSBezierPath(ovalIn: NSRect(x: 0, y: lineY - 3, width: 6, height: 6)).fill()
        NSRect(x: 5, y: lineY - 1, width: tag.minX - 4, height: 2).fill()
        NSBezierPath(roundedRect: tag, xRadius: 5, yRadius: 5).fill()
        text.draw(in: NSRect(x: tag.minX + 7, y: tag.midY - side.height / 2, width: width - 14, height: side.height))
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }
}

/// A row's bullet or checkbox. A click does its action, and a drag moves the row.
final class BulletButton: NSButton {
    var onDrag: ((NSEvent) -> Void)?
    /// Whether a drag moves the row now. The pointer is an open hand if so.
    var isDraggable = false {
        didSet {
            if isDraggable != oldValue {
                window?.invalidateCursorRects(for: self)
            }
        }
    }

    override func resetCursorRects() {
        if isDraggable {
            addCursorRect(bounds, cursor: .openHand)
        }
    }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled, let window else { return }
        let start = event.locationInWindow
        while let next = window.nextEvent(matching: [.leftMouseUp, .leftMouseDragged]) {
            let point = next.locationInWindow
            if next.type == .leftMouseUp {
                if bounds.contains(convert(point, from: nil)) {
                    sendAction(action, to: target)
                }
                return
            }
            if hypot(point.x - start.x, point.y - start.y) > 3 {
                onDrag?(event)
                return
            }
        }
    }
}
