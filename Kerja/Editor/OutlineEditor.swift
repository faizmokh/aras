import AppKit
import OutlineCore
import SwiftUI

/// Hosts the AppKit outline editor inside SwiftUI.
struct OutlineEditor: NSViewRepresentable {
    let store: OutlineStore
    let rootID: UUID?

    func makeCoordinator() -> OutlineEditorController {
        OutlineEditorController(store: store)
    }

    func makeNSView(context: Context) -> NSScrollView {
        context.coordinator.scrollView
    }

    func updateNSView(_ nsView: NSScrollView, context: Context) {
        context.coordinator.show(root: rootID)
    }
}

/// Shows the visible rows in a table, one TextKit 2 text view per row, and turns
/// key commands into outline operations.
@MainActor
final class OutlineEditorController: NSObject, NSTableViewDataSource, NSTableViewDelegate, RowCellDelegate {
    let scrollView = NSScrollView()

    private let tableView = OutlineTableView()
    private let store: OutlineStore
    private var rows: [Outline.Row] = []
    private var rootID: UUID?
    private var hasLoaded = false

    init(store: OutlineStore) {
        self.store = store
        super.init()

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("outline"))
        column.resizingMask = .autoresizingMask
        tableView.addTableColumn(column)
        tableView.headerView = nil
        tableView.style = .plain
        tableView.backgroundColor = .clear
        tableView.selectionHighlightStyle = .none
        tableView.intercellSpacing = .zero
        tableView.usesAutomaticRowHeights = true
        tableView.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        tableView.dataSource = self
        tableView.delegate = self

        scrollView.documentView = tableView
        scrollView.hasVerticalScroller = true
        scrollView.drawsBackground = false
        scrollView.contentInsets = NSEdgeInsets(top: 8, left: 0, bottom: 24, right: 0)
    }

    /// Shows the children of `root`. Called on every SwiftUI update, so it does
    /// nothing unless the zoom target changed.
    func show(root: UUID?) {
        guard !hasLoaded || root != rootID else { return }
        hasLoaded = true
        rootID = root
        if store.outline.children(of: root).isEmpty {
            // There is always a row to type into.
            store.update { $0.insert(parent: root) }
        }
        reload()
        if let first = rows.first {
            // The view is not in a window yet on the first pass.
            DispatchQueue.main.async { [weak self] in
                self?.focus(first.id, caret: 0)
            }
        }
    }

    // MARK: Table

    func numberOfRows(in tableView: NSTableView) -> Int {
        rows.count
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard rows.indices.contains(row), let node = store.outline[rows[row].id] else { return nil }
        let cell = tableView.makeView(withIdentifier: RowCellView.reuseIdentifier, owner: self) as? RowCellView
            ?? RowCellView()
        cell.identifier = RowCellView.reuseIdentifier
        cell.delegate = self
        cell.configure(node: node, depth: rows[row].depth, hasChildren: store.outline.hasChildren(node.id))
        return cell
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        false
    }

    private func reload(focus id: UUID? = nil, caret: Int = 0) {
        rows = store.outline.visibleRows(root: rootID)
        tableView.reloadData()
        if let id {
            focus(id, caret: caret)
        }
    }

    private func focus(_ id: UUID, caret: Int) {
        guard let row = rows.firstIndex(where: { $0.id == id }) else { return }
        tableView.scrollRowToVisible(row)
        guard let cell = tableView.view(atColumn: 0, row: row, makeIfNecessary: true) as? RowCellView else {
            return
        }
        let textView = cell.rowTextView
        tableView.window?.makeFirstResponder(textView)
        let length = (textView.string as NSString).length
        textView.setSelectedRange(NSRange(location: min(max(caret, 0), length), length: 0))
    }

    // MARK: RowCellDelegate

    func rowCell(_ cell: RowCellView, didChangeText text: String) {
        guard let id = cell.nodeID, let node = store.outline[id] else { return }

        // Typing "[] " at the start of a bullet turns it into a task.
        if node.kind == .bullet, let prefix = ["[] ", "[ ] "].first(where: text.hasPrefix) {
            store.update {
                $0.setKind(.task, for: id)
                $0.setText(String(text.dropFirst(prefix.count)), for: id)
            }
            reload(focus: id, caret: 0)
            return
        }

        store.update { $0.setText(text, for: id) }
        let row = tableView.row(for: cell)
        if row >= 0 {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0
                tableView.noteHeightOfRows(withIndexesChanged: IndexSet(integer: row))
            }
        }
    }

    func rowCell(_ cell: RowCellView, perform command: RowCommand) -> Bool {
        guard let id = cell.nodeID, let index = rows.firstIndex(where: { $0.id == id }) else { return false }
        let caret = cell.rowTextView.selectedRange().location
        let root = rootID

        switch command {
        case .split:
            let target = store.update { $0.split(id, atUTF16Offset: caret) }
            reload(focus: target, caret: 0)

        case .indent:
            if store.update({ $0.indent(id) }) {
                reload(focus: id, caret: caret)
            }

        case .outdent:
            if store.update({ $0.outdent(id, root: root) }) {
                reload(focus: id, caret: caret)
            }

        case .mergeBackward:
            if let target = store.update({ $0.mergeWithPrevious(id, root: root) }) {
                reload(focus: target.id, caret: target.utf16Offset)
            }

        case .focusPrevious:
            guard index > 0 else { return false }
            let previous = rows[index - 1].id
            focus(previous, caret: store.outline[previous]?.text.utf16.count ?? 0)

        case .focusNext:
            guard index < rows.count - 1 else { return false }
            focus(rows[index + 1].id, caret: caret)

        case .moveUp:
            if store.update({ $0.moveUp(id) }) {
                reload(focus: id, caret: caret)
            }

        case .moveDown:
            if store.update({ $0.moveDown(id) }) {
                reload(focus: id, caret: caret)
            }

        case .toggleCompleted:
            store.update { $0.toggleCompleted(id) }
            reload(focus: id, caret: caret)
        }
        return true
    }

    func rowCellDidToggleDisclosure(_ cell: RowCellView) {
        guard let id = cell.nodeID else { return }
        store.update { $0.toggleCollapsed(id) }
        reload()
    }

    func rowCellDidClickBullet(_ cell: RowCellView) {
        guard let id = cell.nodeID, let node = store.outline[id] else { return }
        if node.kind == .task {
            store.update { $0.toggleCompleted(id) }
            reload()
        } else {
            store.zoomRootID = id
        }
    }
}

/// Lets a click put the caret straight into a row's text view. A plain table
/// view holds back first responder from text in rows that are not selected.
private final class OutlineTableView: NSTableView {
    override func validateProposedFirstResponder(_ responder: NSResponder, for event: NSEvent?) -> Bool {
        true
    }
}
