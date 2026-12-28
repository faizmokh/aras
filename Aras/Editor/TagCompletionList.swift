import AppKit

/// The tags that finish the one being typed, in a small panel under the caret.
/// It never takes the keyboard: the text view moves the selection in it.
@MainActor
final class TagCompletionList {
    struct Item: Equatable {
        var name: String
        var count: Int
    }

    private let panel: NSPanel
    private let view = TagCompletionListView()

    /// A click on a tag picks it.
    var onPick: ((Int) -> Void)? {
        get { view.onPick }
        set { view.onPick = newValue }
    }

    var isShown: Bool { panel.isVisible }

    init() {
        panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isReleasedWhenClosed = false
        panel.contentView = view
    }

    /// `typed` is how many letters after the `#` are already there, which are
    /// set heavier in each name.
    func update(items: [Item], selected: Int, typed: Int) {
        view.items = items
        view.selected = selected
        view.typed = typed
        view.needsDisplay = true
    }

    /// Shows the list with its top left corner at `point` on the screen, under `parent`'s caret.
    func show(at point: NSPoint, over parent: NSWindow) {
        let size = view.fittingListSize
        panel.setFrame(NSRect(x: point.x, y: point.y - size.height, width: size.width, height: size.height), display: true)
        panel.invalidateShadow()
        guard !panel.isVisible else { return }
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            panel.alphaValue = 1
        } else {
            panel.alphaValue = 0
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.1
                panel.animator().alphaValue = 1
            }
        }
        parent.addChildWindow(panel, ordered: .above)
    }

    func hide() {
        guard panel.isVisible else { return }
        panel.parent?.removeChildWindow(panel)
        panel.orderOut(nil)
    }
}

private final class TagCompletionListView: NSView {
    var items: [TagCompletionList.Item] = []
    var selected = 0
    var typed = 0
    var onPick: ((Int) -> Void)?

    private static let rowHeight: CGFloat = 24
    private static let padding: CGFloat = 4
    private static let width: CGFloat = 200
    private static let font = NSFont.systemFont(ofSize: 13)

    override var isFlipped: Bool { true }

    var fittingListSize: NSSize {
        NSSize(width: Self.width, height: CGFloat(items.count) * Self.rowHeight + 2 * Self.padding)
    }

    override func draw(_ dirtyRect: NSRect) {
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 8, yRadius: 8)
        NSColor.windowBackgroundColor.setFill()
        shape.fill()
        NSColor.separatorColor.setStroke()
        shape.stroke()

        for (index, item) in items.enumerated() {
            let row = NSRect(
                x: Self.padding, y: Self.padding + CGFloat(index) * Self.rowHeight,
                width: bounds.width - 2 * Self.padding, height: Self.rowHeight
            )
            if index == selected {
                NSColor.controlAccentColor.withAlphaComponent(0.14).setFill()
                NSBezierPath(roundedRect: row, xRadius: 5, yRadius: 5).fill()
            }
            let count = NSAttributedString(string: "\(item.count)", attributes: [
                .font: RowStyle.metaFont, .foregroundColor: RowStyle.secondaryText,
            ])
            let countSize = count.size()
            count.draw(at: NSPoint(x: row.maxX - 8 - countSize.width, y: row.midY - countSize.height / 2))

            let paragraph = NSMutableParagraphStyle()
            paragraph.lineBreakMode = .byTruncatingTail
            let name = NSMutableAttributedString(string: "#" + item.name, attributes: [
                .font: Self.font, .foregroundColor: NSColor.labelColor, .paragraphStyle: paragraph,
            ])
            // The part already typed, with its "#".
            let heavy = min(typed + 1, name.length)
            name.addAttribute(.font, value: NSFont.systemFont(ofSize: 13, weight: .semibold), range: NSRange(location: 0, length: heavy))
            let height = ceil(name.size().height)
            name.draw(in: NSRect(
                x: row.minX + 8, y: row.midY - height / 2, width: row.width - 28 - countSize.width, height: height
            ))
        }
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    override func mouseDown(with event: NSEvent) {
        let y = convert(event.locationInWindow, from: nil).y - Self.padding
        let index = Int(floor(y / Self.rowHeight))
        if items.indices.contains(index) {
            onPick?(index)
        }
    }
}
