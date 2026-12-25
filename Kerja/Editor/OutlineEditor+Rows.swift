import AppKit
import OutlineCore

/// Whole rows: selecting them, editing several at once, the clipboard and dragging.
extension OutlineEditorController: OutlineTableViewHandling {
    var hasRowSelection: Bool { selection != nil }

    var canPasteRows: Bool {
        selection != nil && !showsToday
            && NSPasteboard.general.availableType(from: [.outlineRows, .string]) != nil
    }

    // MARK: Selecting

    /// Selects rows and gives the table the keyboard.
    func select(_ wanted: RowSelection) {
        setSelection(wanted)
        tableView.window?.makeFirstResponder(tableView)
        scrollToHead()
    }

    private func scrollToHead() {
        if let head = selection?.head, let row = rowIndex(of: head) {
            tableView.scrollRowToVisible(row)
        }
    }

    func setSelection(_ wanted: RowSelection?) {
        guard wanted != selection else { return }
        selection = wanted
        updateHighlight()
        showHighlight()
    }

    /// Works out which rows are selected, those under a selected row included.
    /// A selection whose rows are gone goes too.
    func updateHighlight() {
        highlighted = []
        guard let selection else { return }
        guard let range = selection.range(in: rows) else {
            self.selection = nil
            return
        }
        highlighted = Set(rows[range].map(\.id))
        if showsToday {
            let picked = highlighted
            highlighted.formUnion(rows.map(\.id).filter { store.outline.hasAncestor(of: $0, in: picked) })
        } else {
            // A parent is always listed before its children.
            for row in rows[range.lowerBound...] {
                if let parent = store.outline[row.id]?.parentID, highlighted.contains(parent) {
                    highlighted.insert(row.id)
                }
            }
        }
    }

    private func showHighlight() {
        tableView.enumerateAvailableRowViews { rowView, row in
            guard rows.indices.contains(row), let cell = rowView.view(atColumn: 0) as? RowCellView else { return }
            cell.isRowSelected = highlighted.contains(rows[row].id)
        }
    }

    /// The selected rows that are not under another selected row, in list order.
    private var selectedRoots: [UUID] {
        guard let range = selection?.range(in: rows) else { return [] }
        return store.outline.topmost(of: rows[range].map(\.id))
    }

    // MARK: Commands

    func perform(_ command: RowSelectionCommand) {
        if case .selectAll = command {
            selectAllRows()
            return
        }
        guard var selection else { return }
        switch command {
        case .extendUp, .extendDown:
            var isDown = false
            if case .extendDown = command { isDown = true }
            selection.extend(down: isDown, in: rows, of: store.outline)
            setSelection(selection)
            scrollToHead()
        case .selectAll:
            break
        case .leaveUp, .leaveDown:
            guard let head = rowIndex(of: selection.head) else { return }
            var step = -1
            if case .leaveDown = command { step = 1 }
            let row = min(max(head + step, 0), rows.count - 1)
            focus(rows[row].id, caret: .max)
        case .leaveAtStart:
            focus(selection.head, caret: 0)
        case .leaveAtEnd:
            focus(selection.head, caret: .max)
        case .clear:
            setSelection(nil)
        case .copy:
            copySelection()
        case .cut:
            deleteSelection(copyingFirst: true)
        case .paste:
            pasteAfterSelection()
        case .row(let command):
            performOnSelection(command)
        }
    }

    func selectAllRows() {
        guard let first = rows.first, let last = rows.last else { return }
        setSelection(RowSelection(anchor: first.id, head: last.id))
        tableView.window?.makeFirstResponder(tableView)
    }

    /// Does what a menu command does to one row to every selected row, as one
    /// undo step. The rows stay selected.
    func performOnSelection(_ command: RowCommand) {
        guard let selection else { return }
        let roots = selectedRoots
        let root = rootID
        if showsToday {
            switch command {
            case .indent, .outdent, .moveUp, .moveDown, .collapse, .expand:
                // The list is flat and sorted by date.
                return
            default:
                break
            }
        }

        switch command {
        case .indent:
            store.update { _ = $0.indent(roots) }
        case .outdent:
            store.update { _ = $0.outdent(roots, root: root) }
        case .moveUp:
            store.update { _ = $0.moveUp(roots) }
        case .moveDown:
            store.update { _ = $0.moveDown(roots) }
        case .toggleCompleted:
            let ids = rows.map(\.id).filter(highlighted.contains)
            store.update { $0.toggleCompleted(ids) }
        case .collapse, .expand:
            let ids = roots.filter {
                store.outline.hasChildren($0) && store.outline[$0]?.isCollapsed != (command == .collapse)
            }
            // The ends of the selection may be about to be hidden.
            if command == .collapse, let first = roots.first, let last = roots.last {
                self.selection = RowSelection(anchor: first, head: last)
            }
            store.update { outline in ids.forEach { outline.toggleCollapsed($0) } }
        case .deleteRow:
            deleteSelection(copyingFirst: false)
            return
        case .zoomIn, .zoomOut:
            // These are about one row, the one the selection reaches.
            focus(selection.head, caret: 0)
            performOnFocusedRow(command)
            return
        default:
            focus(selection.head, caret: .max)
            return
        }
        reload()
        scrollToHead()
    }

    private func deleteSelection(copyingFirst: Bool) {
        let roots = selectedRoots
        guard let first = selection?.range(in: rows)?.lowerBound, confirmDeletingHiddenRows(under: roots) else {
            return
        }
        if copyingFirst {
            copySelection()
        }
        let root = rootID
        let previous = rows[..<first].last { !highlighted.contains($0.id) }?.id
        store.update { outline in
            outline.delete(roots)
            if outline.children(of: root).isEmpty {
                outline.insert(parent: root)
            }
        }
        setSelection(nil)
        reload()
        if let previous {
            focus(previous, caret: .max)
        } else if let first = rows.first {
            focus(first.id, caret: 0)
        }
    }

    /// A filter can list a row without all that is under it. Deleting many such
    /// rows would take away things that were never on screen, so ask first.
    private func confirmDeletingHiddenRows(under roots: [UUID]) -> Bool {
        guard !search.isEmpty else { return true }
        let hidden = store.outline.subtrees(of: roots).count - highlighted.count
        guard hidden > 0 else { return true }
        let alert = NSAlert()
        alert.messageText = "Delete rows hidden by the filter too?"
        alert.informativeText = hidden == 1
            ? "1 row under the selected rows does not match the filter. It will be deleted with them."
            : "\(hidden) rows under the selected rows do not match the filter. They will be deleted with them."
        alert.addButton(withTitle: "Delete").hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn
    }

    // MARK: Clipboard

    private func copySelection() {
        let roots = selectedRoots
        guard !roots.isEmpty else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        // Text for other apps, and the rows themselves for Kerja, so due dates
        // and notes come along.
        pasteboard.setString(store.outline.markdown(of: roots), forType: .string)
        if let data = try? JSONEncoder().encode(store.outline.subtrees(of: roots)) {
            pasteboard.setData(data, forType: .outlineRows)
        }
    }

    private static func rows(on pasteboard: NSPasteboard) -> [OutlineNode]? {
        guard let data = pasteboard.data(forType: .outlineRows),
              let nodes = try? JSONDecoder().decode([OutlineNode].self, from: data), !nodes.isEmpty else {
            return nil
        }
        return nodes
    }

    /// Pastes below the selected rows, next to the last of them.
    private func pasteAfterSelection() {
        guard !showsToday, let last = selectedRoots.last, let node = store.outline[last] else { return }
        let siblings = store.outline.children(of: node.parentID)
        let index = (siblings.firstIndex { $0.id == last } ?? siblings.count - 1) + 1
        if let nodes = Self.rows(on: .general) {
            insert(nodes, parent: node.parentID, at: index, replacing: nil)
        } else if let text = NSPasteboard.general.string(forType: .string), !OutlinePaste.parse(text).isEmpty {
            let target = store.update { outline -> (id: UUID, utf16Offset: Int)? in
                let id = outline.insert(parent: node.parentID, at: index)
                return outline.paste(text, into: id, replacingUTF16Range: 0..<0)
            }
            if let target {
                reload(focus: target.id, caret: target.utf16Offset)
            }
        }
    }

    /// Pastes copied rows while the caret is in a row: below it, or in its
    /// place if it is empty. Returns `false` if there are none to paste.
    func rowCell(_ cell: RowCellView, pasteRowsFrom pasteboard: NSPasteboard) -> Bool {
        guard !showsToday, let id = cell.nodeID, let node = store.outline[id],
              let nodes = Self.rows(on: pasteboard) else { return false }
        let outline = store.outline
        if outline.hasChildren(id), !node.isCollapsed {
            // The next line on screen is the first child.
            insert(nodes, parent: id, at: 0, replacing: nil)
            return true
        }
        let index = outline.children(of: node.parentID).firstIndex { $0.id == id } ?? 0
        let isEmpty = node.text.isEmpty && node.note.isEmpty && !outline.hasChildren(id)
        insert(nodes, parent: node.parentID, at: index + 1, replacing: isEmpty ? id : nil)
        return true
    }

    private func insert(_ nodes: [OutlineNode], parent: UUID?, at index: Int, replacing empty: UUID?) {
        let new = store.update { outline -> [UUID] in
            let new = outline.insertCopies(of: nodes, parent: parent, at: index)
            if let empty {
                outline.delete(empty)
            }
            return new
        }
        keepWhileSearching(new)
        if let last = new.last {
            reload(focus: last, caret: .max)
        }
    }

    // MARK: Selecting with the mouse

    /// A Shift-click in a row's text selects from the row that had the caret.
    func rowCellExtendSelection(_ cell: RowCellView) -> Bool {
        let anchor = shiftClickAnchor
        shiftClickAnchor = nil
        guard let anchor, let id = cell.nodeID, anchor != id, rowIndex(of: anchor) != nil else { return false }
        select(RowSelection(anchor: anchor, head: id))
        return true
    }

    /// The mouse is held down after a press in a row's text. Once it is over
    /// another row, whole rows are selected in place of text.
    func rowCell(_ cell: RowCellView, dragSelectingTo point: NSPoint) {
        guard let id = cell.nodeID, !rows.isEmpty else { return }
        let y = tableView.convert(point, from: nil).y
        var row = tableView.row(at: NSPoint(x: 1, y: y))
        if row < 0 {
            row = y < 0 ? 0 : rows.count - 1
        }
        guard rows.indices.contains(row) else { return }
        setSelection(rows[row].id == id ? nil : RowSelection(anchor: id, head: rows[row].id))
    }

    func rowCellDidEndDragSelecting(_ cell: RowCellView) {
        guard selection != nil else { return }
        cell.rowTextView.setSelectedRange(NSRange(location: 0, length: 0))
        tableView.window?.makeFirstResponder(tableView)
    }

    // MARK: Dragging rows

    /// Starts dragging a row by its bullet, or all the selected rows if it is one of them.
    func rowCell(_ cell: RowCellView, beginDragWith event: NSEvent) {
        // The places between rows are clear only when every row is listed.
        guard !showsToday, search.isEmpty, let id = cell.nodeID else { return }
        dragged = highlighted.contains(id) ? selectedRoots : [id]
        guard let (image, frame) = dragImage() else { return }
        let item = NSPasteboardItem()
        item.setString("", forType: .outlineRowDrag)
        let dragging = NSDraggingItem(pasteboardWriter: item)
        dragging.setDraggingFrame(frame, contents: image)
        tableView.beginDraggingSession(with: [dragging], event: event, source: tableView)
    }

    /// A picture of the dragged rows that are on screen, the first few of them.
    private func dragImage() -> (NSImage, NSRect)? {
        var parts: [(NSBitmapImageRep, NSRect)] = []
        let onScreen = tableView.rows(in: tableView.visibleRect)
        guard let range = Range(onScreen) else { return nil }
        let moving = Set(dragged)
        for row in range where rows.indices.contains(row) && parts.count < 8 {
            let id = rows[row].id
            guard moving.contains(id) || store.outline.hasAncestor(of: id, in: moving),
                  let cell = tableView.view(atColumn: 0, row: row, makeIfNecessary: false),
                  let bitmap = cell.bitmapImageRepForCachingDisplay(in: cell.bounds) else { continue }
            cell.cacheDisplay(in: cell.bounds, to: bitmap)
            parts.append((bitmap, cell.convert(cell.bounds, to: tableView)))
        }
        guard let first = parts.first else { return nil }
        let frame = parts.dropFirst().reduce(first.1) { $0.union($1.1) }
        let image = NSImage(size: frame.size, flipped: true) { _ in
            for (bitmap, rect) in parts {
                bitmap.draw(
                    in: rect.offsetBy(dx: -frame.minX, dy: -frame.minY),
                    from: .zero, operation: .sourceOver, fraction: 0.8, respectFlipped: true, hints: nil
                )
            }
            return true
        }
        return (image, frame)
    }

    private func dropTarget(for info: any NSDraggingInfo) -> (target: Outline.DropTarget, gap: Int)? {
        guard !dragged.isEmpty, info.draggingSource as? NSTableView === tableView,
              !showsToday, search.isEmpty else { return nil }
        let point = tableView.convert(info.draggingLocation, from: nil)
        var gap = tableView.row(at: NSPoint(x: 1, y: point.y))
        if gap < 0 {
            gap = point.y < 0 ? 0 : rows.count
        } else if point.y > tableView.rect(ofRow: gap).midY {
            gap += 1
        }
        let depth = RowCellView.depth(atX: point.x, width: tableView.bounds.width)
        return (
            store.outline.dropTarget(gap: gap, depth: depth, moving: dragged, in: rows, root: rootID),
            gap
        )
    }

    func tableView(
        _ tableView: NSTableView,
        validateDrop info: any NSDraggingInfo,
        proposedRow row: Int,
        proposedDropOperation dropOperation: NSTableView.DropOperation
    ) -> NSDragOperation {
        guard let (target, gap) = dropTarget(for: info) else {
            self.tableView.hideDropLine()
            return []
        }
        let width = tableView.bounds.width
        let y = gap < rows.count ? tableView.rect(ofRow: gap).minY : tableView.rect(ofRow: rows.count - 1).maxY
        self.tableView.showDropLine(
            from: RowCellView.bulletCenter(depth: target.depth, width: width),
            to: width - RowCellView.columnInset(width: width) - 16,
            y: max(y, 3)
        )
        return .move
    }

    func tableView(
        _ tableView: NSTableView,
        acceptDrop info: any NSDraggingInfo,
        row: Int,
        dropOperation: NSTableView.DropOperation
    ) -> Bool {
        self.tableView.hideDropLine()
        guard let (target, _) = dropTarget(for: info) else { return false }
        let ids = dragged
        guard store.update({ $0.move(ids, to: target) }) else { return false }
        if selection != nil, highlighted.contains(ids[0]) {
            reload()
            self.tableView.window?.makeFirstResponder(self.tableView)
            scrollToHead()
        } else {
            reload(focus: ids[0], caret: .max)
        }
        return true
    }

    func dragEnded() {
        dragged = []
    }
}
