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
        dropLine.lineY = min(max(y - top, 4), DropLineView.height - 4)
        let frame = NSRect(x: x - 4, y: top, width: max(end - x + 4, 80), height: DropLineView.height)
        if dropLine.superview == nil {
            dropLine.frame = frame
            addSubview(dropLine)
        } else if dropLine.frame != frame {
            // It glides from one place to the next.
            NSAnimationContext.runAnimationGroup { context in
                context.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : 0.08
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                context.allowsImplicitAnimation = true
                dropLine.animator().frame = frame
            }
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

/// A scroll view takes clicks in its content insets for itself. The page header
/// lies there, so this hands them on to it.
final class OutlineScrollView: NSScrollView {
    /// What is shown in the top inset, beside the document in the clip view.
    weak var insetView: NSView?

    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        guard hit === self, let insetView, !insetView.isHidden else { return hit }
        return insetView.hitTest(contentView.convert(point, from: superview)) ?? hit
    }
}

/// A line with a ring at its start, at the level the rows would have, and at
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
        NSColor.controlAccentColor.setStroke()
        let ring = NSBezierPath(ovalIn: NSRect(x: 1, y: lineY - 3, width: 6, height: 6))
        ring.lineWidth = 2
        ring.stroke()
        NSRect(x: 8, y: lineY - 1, width: tag.minX - 7, height: 2).fill()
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
    /// Whether a drag moves the row now.
    var isDraggable = false
    /// Told when the pointer comes over a bullet that zooms, and when it leaves.
    var onHover: ((Bool) -> Void)?
    /// Told when the mouse goes down on a bullet that zooms, and when it is let go.
    var onPress: ((Bool) -> Void)?
    /// Whether a click zooms into the row. The pointer then brings up a disc and a tooltip.
    var zoomsOnClick = false {
        didSet {
            guard zoomsOnClick != oldValue else { return }
            toolTip = zoomsOnClick ? "Zoom In (⌘])" : nil
            if !zoomsOnClick {
                isHovered = false
            }
        }
    }
    private var hoverArea: NSTrackingArea?
    private(set) var isHovered = false {
        didSet {
            if isHovered != oldValue {
                onHover?(isHovered)
            }
        }
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .pointingHand)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        // Only its own: the tooltip keeps an area here too.
        guard hoverArea == nil else { return }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self
        )
        addTrackingArea(area)
        hoverArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = zoomsOnClick
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
    }

    /// A row that scrolls away or is used again gets no word that the pointer left.
    func endHover() {
        isHovered = false
    }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled, let window else { return }
        let start = event.locationInWindow
        let gives = zoomsOnClick
        if gives {
            onPress?(true)
            // The loop below keeps the events, so the press is shown now.
            CATransaction.flush()
        }
        defer {
            if gives {
                onPress?(false)
            }
        }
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

extension NSView {
    /// The view at `scale` of its size around its own centre. A view's layer
    /// is anchored at a corner, so a plain scale would pull it to one side.
    func scale(aboutCenter scale: CGFloat) -> CATransform3D {
        var transform = CATransform3DMakeTranslation(bounds.midX, bounds.midY, 0)
        transform = CATransform3DScale(transform, scale, scale, 1)
        return CATransform3DTranslate(transform, -bounds.midX, -bounds.midY, 0)
    }

    /// Gives a little under the pointer while the mouse is down, and springs back when it is let go.
    func showPress(_ isPressed: Bool) {
        guard let layer else { return }
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            layer.removeAnimation(forKey: "press")
            return
        }
        let press = CABasicAnimation(keyPath: "transform")
        press.fromValue = layer.presentation()?.transform ?? CATransform3DIdentity
        press.toValue = isPressed ? scale(aboutCenter: 0.8) : CATransform3DIdentity
        press.duration = isPressed ? 0.08 : 0.18
        press.timingFunction = isPressed
            ? CAMediaTimingFunction(name: .easeOut) : CAMediaTimingFunction(controlPoints: 0.3, 1.5, 0.5, 1)
        // Held small for as long as the mouse is down.
        press.fillMode = .forwards
        press.isRemovedOnCompletion = !isPressed
        layer.add(press, forKey: "press")
    }
}

/// The disc behind a bullet under the pointer, which says a click zooms in.
final class BulletHoverDisc: NSView {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        alphaValue = 0
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func setShown(_ isShown: Bool) {
        let isStill = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        NSAnimationContext.runAnimationGroup { context in
            // In a little faster than out, so the disc answers the pointer and leaves quietly.
            context.duration = isStill ? 0 : (isShown ? 0.12 : 0.2)
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            animator().alphaValue = isShown ? 1 : 0
        }
        guard !isStill, let layer else { return }
        // It grows out of the bullet, so the two read as one control.
        let small = scale(aboutCenter: 0.3)
        let bloom = CABasicAnimation(keyPath: "transform")
        bloom.fromValue = isShown ? small : CATransform3DIdentity
        bloom.toValue = isShown ? CATransform3DIdentity : small
        bloom.duration = isShown ? 0.18 : 0.2
        bloom.timingFunction = isShown
            ? CAMediaTimingFunction(controlPoints: 0.3, 1.5, 0.5, 1) : CAMediaTimingFunction(name: .easeOut)
        layer.add(bloom, forKey: "bloom")
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.labelColor.withAlphaComponent(0.12).setFill()
        NSBezierPath(ovalIn: bounds).fill()
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }
}
