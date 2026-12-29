import AppKit
import OutlineCore

/// What the editor remembers while rows are being dragged.
struct RowDrag {
    /// The rows being moved, without the ones under them.
    var roots: [UUID] = []
    /// Every row that goes along, listed or not.
    var all: Set<UUID> = []
    /// The row the drop would put them under.
    var parent: UUID?
    /// Where the pointer was last seen, in the table.
    var point: NSPoint?
    /// The collapsed row the pointer is resting on, and what opens it.
    var resting: UUID?
    var timer: Timer?
    /// Collapsed rows that were opened to look inside. They close again
    /// unless the rows are dropped in them.
    var opened: [UUID] = []
}

/// Moving rows by dragging their bullets. A line shows where they would land
/// and names the row they would go under.
extension OutlineEditorController {
    /// How long the pointer rests on a collapsed row before it opens.
    private static let openingDelay: TimeInterval = 0.6

    /// The places between rows are clear only when every row is listed.
    var canDragRows: Bool { !showsToday && search.isEmpty }

    /// Starts dragging a row by its bullet, or all the selected rows if it is one of them.
    func rowCell(_ cell: RowCellView, beginDragWith event: NSEvent) {
        guard canDragRows, let id = cell.nodeID else { return }
        beginDrag(of: highlighted.contains(id) ? selectedRoots : [id])
        guard let image = dragImage() else {
            dragEnded()
            return
        }
        let item = NSPasteboardItem()
        item.setString("", forType: .outlineRowDrag)
        let dragging = NSDraggingItem(pasteboardWriter: item)
        // Below and right of the pointer, so it never covers the line's dot.
        let start = tableView.convert(event.locationInWindow, from: nil)
        dragging.setDraggingFrame(NSRect(origin: NSPoint(x: start.x + 12, y: start.y + 8), size: image.size), contents: image)
        tableView.beginDraggingSession(with: [dragging], event: event, source: tableView)
    }

    func beginDrag(of roots: [UUID]) {
        drag = RowDrag(roots: roots, all: Set(store.outline.subtrees(of: roots).map(\.id)))
        store.draggedIDs = roots
        markRows()
    }

    /// The first row as a small card, with a count if more go along.
    private func dragImage() -> NSImage? {
        guard let first = drag.roots.first, let node = store.outline[first] else { return nil }
        let text = NSTextStorage(string: node.text.isEmpty ? "Untitled" : node.text)
        RowStyle.apply(to: text, isCompleted: node.isCompleted)
        let count = drag.all.count > 1 ? NSAttributedString(string: "\(drag.all.count)", attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .semibold),
            .foregroundColor: NSColor.white,
        ]) : nil

        let textWidth = min(ceil(text.size().width), 240)
        let badgeWidth = count.map { max(ceil($0.size().width) + 10, 18) } ?? 0
        let height: CGFloat = 28
        let size = NSSize(width: 28 + textWidth + 10 + (count == nil ? 0 : badgeWidth + 6), height: height)
        let isTask = node.kind == .task
        let symbol = NSImage(
            systemSymbolName: isTask ? (node.isCompleted ? "checkmark.circle.fill" : "circle") : "circle.fill",
            accessibilityDescription: nil
        )?.withSymbolConfiguration(
            NSImage.SymbolConfiguration(pointSize: isTask ? 13 : 5, weight: .semibold)
                .applying(.init(paletteColors: [.secondaryLabelColor]))
        )
        let appearance = tableView.effectiveAppearance
        return NSImage(size: size, flipped: true) { bounds in
            appearance.performAsCurrentDrawingAppearance {
                let card = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 6, yRadius: 6)
                NSColor.textBackgroundColor.setFill()
                card.fill()
                NSColor.separatorColor.setStroke()
                card.stroke()
                if let symbol {
                    let side = symbol.size
                    symbol.draw(in: NSRect(
                        x: 14 - side.width / 2, y: (height - side.height) / 2, width: side.width, height: side.height
                    ))
                }
                text.draw(
                    with: NSRect(x: 28, y: (height - RowStyle.lineHeight) / 2, width: textWidth, height: RowStyle.lineHeight),
                    options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine]
                )
                if let count {
                    let badge = NSRect(x: 28 + textWidth + 8, y: (height - 18) / 2, width: badgeWidth, height: 18)
                    NSColor.controlAccentColor.setFill()
                    NSBezierPath(roundedRect: badge, xRadius: 9, yRadius: 9).fill()
                    let side = count.size()
                    count.draw(at: NSPoint(x: badge.midX - side.width / 2, y: badge.midY - side.height / 2))
                }
            }
            return true
        }
    }

    // MARK: Over the outline

    private func dropTarget(at point: NSPoint) -> (target: Outline.DropTarget, gap: Int) {
        var gap = tableView.row(at: NSPoint(x: 1, y: point.y))
        if gap < 0 {
            gap = point.y < 0 ? 0 : rows.count
        } else if point.y > tableView.rect(ofRow: gap).midY {
            gap += 1
        }
        let depth = RowCellView.depth(atX: point.x, width: tableView.bounds.width)
        return (
            store.outline.dropTarget(gap: gap, depth: depth, moving: drag.roots, in: rows, root: rootID),
            gap
        )
    }

    private func accepts(_ info: any NSDraggingInfo) -> Bool {
        !drag.roots.isEmpty && info.draggingSource as? NSTableView === tableView && canDragRows && !rows.isEmpty
    }

    func tableView(
        _ tableView: NSTableView,
        validateDrop info: any NSDraggingInfo,
        proposedRow row: Int,
        proposedDropOperation dropOperation: NSTableView.DropOperation
    ) -> NSDragOperation {
        guard accepts(info) else {
            dragExited()
            return []
        }
        let point = tableView.convert(info.draggingLocation, from: nil)
        drag.point = point
        showDestination(at: point)
        rest(at: point)
        return .move
    }

    /// Draws the line, names the row the drop goes under, and marks that row.
    private func showDestination(at point: NSPoint) {
        let (target, gap) = dropTarget(at: point)
        let width = tableView.bounds.width
        let y = gap < rows.count ? tableView.rect(ofRow: gap).minY : tableView.rect(ofRow: rows.count - 1).maxY
        // The line stops short of the counts and dates it would cover.
        let notes = [gap - 1, gap].filter(rows.indices.contains).compactMap {
            (tableView.view(atColumn: 0, row: $0, makeIfNecessary: false) as? RowCellView)?.metaWidth
        }.max() ?? 0
        tableView.showDropLine(
            from: RowCellView.bulletCenter(depth: target.depth, width: width),
            to: width - RowCellView.columnInset(width: width) - 16 - (notes > 0 ? notes + 8 : 0),
            y: y,
            label: destinationName(target.parent)
        )
        if drag.parent != target.parent {
            drag.parent = target.parent
            markRows()
        }
    }

    func destinationName(_ parent: UUID?) -> String {
        guard let parent, let node = store.outline[parent] else { return "Top level" }
        let name = InlineMarkdown.plainText(node.text).trimmingCharacters(in: .whitespaces)
        return "In " + (name.isEmpty ? "Untitled" : name)
    }

    /// Opens a collapsed row once the pointer has rested on it for a while.
    private func rest(at point: NSPoint) {
        let row = tableView.row(at: NSPoint(x: 1, y: point.y))
        var wanted: UUID?
        if rows.indices.contains(row), let node = store.outline[rows[row].id],
           node.isCollapsed, store.outline.hasChildren(node.id), !drag.all.contains(node.id) {
            wanted = node.id
        }
        guard wanted != drag.resting else { return }
        drag.timer?.invalidate()
        drag.timer = nil
        drag.resting = wanted
        guard let wanted else { return }
        let timer = Timer(timeInterval: Self.openingDelay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.open(wanted) }
        }
        // A drag runs the run loop in a mode of its own.
        RunLoop.main.add(timer, forMode: .common)
        RunLoop.main.add(timer, forMode: .eventTracking)
        drag.timer = timer
    }

    private func open(_ id: UUID) {
        guard drag.resting == id, store.outline[id]?.isCollapsed == true else { return }
        drag.resting = nil
        drag.opened.append(id)
        store.update(undo: .none) { $0.toggleCollapsed(id) }
        reload()
        if let point = drag.point {
            showDestination(at: point)
        }
    }

    /// Closes the rows that were opened along the way, without showing it yet.
    private func closeOpenedRows() {
        let opened = drag.opened.filter { store.outline[$0]?.isCollapsed == false }
        drag.opened = []
        guard !opened.isEmpty else { return }
        store.update(undo: .none) { outline in opened.forEach { outline.toggleCollapsed($0) } }
    }

    // MARK: Letting go

    func tableView(
        _ tableView: NSTableView,
        acceptDrop info: any NSDraggingInfo,
        row: Int,
        dropOperation: NSTableView.DropOperation
    ) -> Bool {
        guard accepts(info) else { return false }
        let target = dropTarget(at: tableView.convert(info.draggingLocation, from: nil)).target
        let ids = drag.roots
        let moved = drag.all
        // The rows on the way to the new place stay open. Closing them all
        // first makes opening those part of the one undo step.
        let around = Set([target.parent].compactMap { $0 } + (target.parent.map { store.outline.ancestors(of: $0).map(\.id) } ?? []))
        let staying = drag.opened.filter(around.contains)
        closeOpenedRows()
        let hasMoved = store.update { outline in
            guard outline.move(ids, to: target) else { return false }
            staying.forEach { outline.toggleCollapsed($0) }
            return true
        }
        let wasSelected = selection != nil && highlighted.contains(ids[0])
        clearDrag()
        guard hasMoved else {
            reload()
            return false
        }
        // The rows were carried here, so they do not glide from where they were.
        jumpsNextChange = true
        if wasSelected {
            reload()
            self.tableView.window?.makeFirstResponder(self.tableView)
            scrollToHead()
        } else {
            reload(focus: ids[0], caret: .max)
        }
        self.tableView.enumerateAvailableRowViews { rowView, row in
            if rows.indices.contains(row), moved.contains(rows[row].id) {
                (rowView.view(atColumn: 0) as? RowCellView)?.flash()
            }
        }
        return true
    }

    /// The drag left the outline. It may come back.
    func dragExited() {
        tableView.hideDropLine()
        drag.timer?.invalidate()
        drag.timer = nil
        drag.resting = nil
        drag.point = nil
        if drag.parent != nil {
            drag.parent = nil
            markRows()
        }
    }

    /// The drag is over, dropped or not.
    func dragEnded() {
        let mustReload = !drag.opened.isEmpty
        closeOpenedRows()
        clearDrag()
        if mustReload {
            reload()
        }
    }

    private func clearDrag() {
        drag.timer?.invalidate()
        drag = RowDrag()
        if !store.draggedIDs.isEmpty {
            store.draggedIDs = []
        }
        tableView.hideDropLine()
        markRows()
    }
}
