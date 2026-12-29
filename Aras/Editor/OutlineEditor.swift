import AppKit
import OutlineCore
import SwiftUI

/// Hosts the AppKit outline editor inside SwiftUI.
struct OutlineEditor: NSViewRepresentable {
    let store: OutlineStore
    let rootID: UUID?
    /// The search text. While it has words in it, only matching rows show.
    let query: String
    /// Shows the tasks due today or overdue as one flat list, not the outline.
    var showsToday = false
    /// Room above the first row. More of it when the rows start under the toolbar.
    var topInset: CGFloat = 8
    /// The page's title and what goes with it. It lies above the first row
    /// and scrolls away with the rows.
    var header: AnyView?

    func makeCoordinator() -> OutlineEditorController {
        OutlineEditorController(store: store)
    }

    func makeNSView(context: Context) -> NSScrollView {
        context.coordinator.scrollView
    }

    func updateNSView(_ nsView: NSScrollView, context: Context) {
        context.coordinator.setHeader(header, rowInset: topInset)
        context.coordinator.show(root: rootID, query: query, today: showsToday)
    }

    /// The editor fills the space it is offered. Without this, SwiftUI asks
    /// the scroll view for its fitting size after every update, and working
    /// that out goes through the constraints of every row on screen.
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSScrollView, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions(by: CGSize(width: 600, height: 400))
    }
}

/// Shows the visible rows in a table, one TextKit 2 text view per row, and turns
/// key commands into outline operations.
@MainActor
final class OutlineEditorController: NSObject, NSTableViewDataSource, NSTableViewDelegate, RowCellDelegate {
    let scrollView = OutlineScrollView()

    let tableView = OutlineTableView()
    let store: OutlineStore
    private(set) var rows: [Outline.Row] = []
    private(set) var rootID: UUID?
    private var hasLoaded = false
    /// The row to put the caret in after the next change of zoom.
    private var focusAfterZoom: UUID?
    private var query = ""
    private(set) var search = OutlineSearch()
    /// Rows that stay in a filtered list although they do not match: the ones
    /// the caret has been in, so a row never vanishes while it is being edited.
    private var keptWhileSearching: Set<UUID> = []
    private var lastFocusedID: UUID?
    /// The index of the row last looked up, where the next search starts.
    private var rowHint = 0
    private var focusAfterSearch = false
    /// Set when a filter is on its way: once the rows are filtered, the caret
    /// goes in the first match.
    private var focusMatchAfterFilter = false
    private(set) var showsToday = false
    /// Every row Today has listed since it opened. They stay listed once
    /// completed or rescheduled, so a row never vanishes while it is edited.
    private var keptInToday: Set<UUID> = []
    /// Finished tasks that stay on the page although Settings hides them: the
    /// ones ticked since the page opened, so a tick can be taken back.
    private var keptCompleted: Set<UUID> = []
    /// The group title above a row in Today, for the first row of each group.
    private var sectionTitles: [UUID: String] = [:]
    /// How many tasks in each group of Today are still to do, by the group's first row.
    private var sectionCounts: [UUID: Int] = [:]
    private let emptyLabel = NSTextField(labelWithString: "Nothing due today")
    /// Task counts under the rows drawn so far, for one version of the outline.
    private var progressCache: [UUID: (completed: Int, total: Int)] = [:]
    private var progressVersion = -1
    /// The row whose note is open to type in. The others show one line of theirs.
    private var openNoteID: UUID?
    /// Whole rows picked out in place of a caret. While there are any, the
    /// table has the keyboard.
    var selection: RowSelection?
    /// Every row that shows as selected.
    var highlighted: Set<UUID> = []
    /// The rows being dragged and where they would go.
    var drag = RowDrag()
    /// The row a Shift-click selects from: where the caret or the selection
    /// was before the click moved it.
    var shiftClickAnchor: UUID?
    /// Cells of rows that went when the list got shorter, ready to be used again.
    private var spareCells: [RowCellView] = []
    /// Draws the page header above the first row, inside the scroll view.
    private let headerHost = NSHostingView(rootView: AnyView(EmptyView()))
    private var hasHeader = false
    private var headerHeight: CGFloat = 0
    private var rowInset: CGFloat = 8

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
        tableView.outlineUndoManager = store.undoManager
        tableView.handler = self
        tableView.focusRingType = .none
        tableView.draggingDestinationFeedbackStyle = .none
        tableView.registerForDraggedTypes([.outlineRowDrag])

        // When Settings builds the editor again, the caret goes back to its row.
        let earlierFocus = store.focusProvider?()?.id
        store.focusProvider = { [weak self] in self?.currentFocus() }
        store.onRestore = { [weak self] focus in self?.didRestore(focus: focus) }
        store.onRemoteChange = { [weak self] focus in self?.didChangeRemotely(focus: focus) }
        store.commandHandler = { [weak self] command in self?.performOnFocusedRow(command) }
        store.moveHandler = { [weak self] ids, parent in self?.move(ids, toEndOf: parent) ?? false }
        store.restoreFocus = { [weak self] focus in self?.restoreFocus(focus) }
        store.onFilterApplied = { [weak self] query in self?.filterWillApply(query) }
        store.onJump = { [weak self] id, root in self?.willJump(to: id, root: root) }
        store.onSearchEnded = { [weak self] in self?.searchEnded() }
        store.leavePageNote = { [weak self] in
            guard let self, let first = rows.first else { return }
            focus(first.id, caret: 0)
        }
        store.onDayChanged = { [weak self] in self?.dayChanged() }
        focusAfterZoom = earlierFocus ?? store.firstFocus

        scrollView.documentView = tableView
        scrollView.hasVerticalScroller = true
        scrollView.drawsBackground = false
        scrollView.automaticallyAdjustsContentInsets = false
        scrollView.contentInsets = NSEdgeInsets(top: 8, left: 0, bottom: 24, right: 0)

        // Beside the table in the clip view, so it scrolls with the rows. Its
        // size is set by hand, and the title bar does not push its contents down.
        headerHost.sizingOptions = []
        headerHost.safeAreaRegions = []
        headerHost.isHidden = true
        scrollView.contentView.addSubview(headerHost)
        scrollView.insetView = headerHost

        emptyLabel.font = .systemFont(ofSize: 13)
        emptyLabel.textColor = .secondaryLabelColor
        emptyLabel.isHidden = true
        emptyLabel.sizeToFit()
        scrollView.addSubview(emptyLabel)
        scrollView.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(
            self, selector: #selector(scrollViewDidResize), name: NSView.frameDidChangeNotification, object: scrollView
        )
    }

    /// Sets what is above the first row: the page header, if any, and then
    /// `rowInset` of room.
    func setHeader(_ header: AnyView?, rowInset: CGFloat) {
        self.rowInset = rowInset
        hasHeader = header != nil
        headerHost.isHidden = header == nil
        if let header {
            headerHost.rootView = AnyView(
                header
                    .fixedSize(horizontal: false, vertical: true)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { [weak self] height in
                        self?.headerHeight = height
                        self?.placeHeader()
                    }
                    .frame(maxHeight: .infinity, alignment: .top)
            )
        } else {
            headerHost.rootView = AnyView(EmptyView())
        }
        placeHeader()
    }

    /// Puts the header right above the first row and makes room for it.
    private func placeHeader() {
        let height = hasHeader ? ceil(headerHeight) : 0
        let frame = NSRect(x: 0, y: -height - rowInset, width: scrollView.contentView.bounds.width, height: height)
        if headerHost.frame != frame {
            headerHost.frame = frame
        }
        let inset = height + rowInset
        guard scrollView.contentInsets.top != inset else { return }
        // Stays at the top if it was there, so the page keeps clear of the toolbar.
        let wasAtTop = scrollView.contentView.bounds.minY <= -scrollView.contentInsets.top + 1
        scrollView.contentInsets.top = inset
        placeEmptyLabel()
        if wasAtTop {
            scrollToTop()
            // And again after this pass of layout, which would put the old position back.
            DispatchQueue.main.async { [weak self] in
                guard let self, scrollView.contentInsets.top == inset else { return }
                scrollToTop()
            }
        }
    }

    /// Where the rows of the next page are now, on the way into a row or back
    /// out of one: how high in the window, and how many levels they shift.
    private struct Rise {
        /// The top of the first row the two pages share, in the window.
        var top: CGFloat
        /// Levels the rows move to the left. Below zero on the way out.
        var levels: Int
    }

    /// Nil unless the page turns into one of its own rows that is on screen,
    /// or back out to the page that holds it.
    private func riseStart(to root: UUID?) -> Rise? {
        guard hasLoaded, tableView.window != nil, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
              root != rootID else { return nil }
        func top(ofRowAt y: CGFloat) -> CGFloat {
            tableView.convert(NSPoint(x: 0, y: y), to: nil).y
        }
        if let root, let row = rowIndex(of: root), tableView.rows(in: tableView.visibleRect).contains(row) {
            // In: the rows under the one that was clicked become the page.
            return Rise(top: top(ofRowAt: tableView.rect(ofRow: row).maxY), levels: rows[row].depth + 1)
        }
        if let old = rootID, store.outline[old] != nil, !rows.isEmpty,
           root.map({ store.outline.hasAncestor(of: old, in: [$0]) }) ?? true {
            // Out: the page's rows go back under their row, wherever it turns out to be.
            return Rise(top: top(ofRowAt: tableView.rect(ofRow: 0).minY), levels: 0)
        }
        return nil
    }

    /// The new page comes from where its rows were on the old one: the row
    /// that was clicked rises into the title as its children slide out to the
    /// margin under it, and the other way round on the way back.
    private func rise(from start: Rise, leaving oldRoot: UUID?) {
        var levels = start.levels
        var end = tableView.convert(NSPoint(x: 0, y: tableView.rect(ofRow: 0).minY), to: nil).y
        if levels == 0 {
            guard let oldRoot, let row = rowIndex(of: oldRoot),
                  tableView.rows(in: tableView.visibleRect).contains(row) else { return }
            levels = -(rows[row].depth + 1)
            end = tableView.convert(NSPoint(x: 0, y: tableView.rect(ofRow: row).maxY), to: nil).y
        } else if headerHeight == 0 {
            // The header of a first page is not measured yet. It will push the rows down by about this much.
            end -= 100
        }
        // The window counts from the bottom, and the layer of the rows from the top.
        let drop = end - start.top
        guard abs(drop) <= 900, let layer = scrollView.contentView.layer else { return }
        let duration = 0.26
        let travel = CABasicAnimation(keyPath: "transform.translation.y")
        travel.fromValue = drop
        travel.toValue = 0
        travel.isAdditive = true
        travel.duration = duration
        travel.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.8, 0.2, 1)
        layer.add(travel, forKey: "rise")
        tableView.enumerateAvailableRowViews { rowView, _ in
            (rowView.view(atColumn: 0) as? RowCellView)?.glide(by: -CGFloat(levels) * RowCellView.indentWidth, duration: duration)
        }
    }

    private func scrollToTop() {
        scrollView.contentView.scroll(to: NSPoint(x: 0, y: -scrollView.contentInsets.top))
        scrollView.reflectScrolledClipView(scrollView.contentView)
    }

    @objc private func scrollViewDidResize() {
        placeHeader()
        placeEmptyLabel()
    }

    /// Shows the children of `root`, filtered by `query`, or the Today list.
    /// Called on every SwiftUI update, so it does nothing unless one of them
    /// changed.
    func show(root: UUID?, query: String, today: Bool = false) {
        let modeChanged = today != showsToday
        if modeChanged {
            showsToday = today
            keptInToday = []
        }
        let rootChanged = !hasLoaded || root != rootID || modeChanged
        if query != self.query {
            self.query = query
            search = OutlineSearch(query)
            keptWhileSearching = []
            keptCompleted = []
            setSelection(nil)
            if !rootChanged {
                // The search field has the keyboard, so leave the caret alone
                // unless the search just closed.
                reload(everyRow: true)
                if let wanted = focusAfterZoom {
                    focusAfterZoom = nil
                    focusAfterSearch = false
                    DispatchQueue.main.async { [weak self] in
                        self?.focus(wanted, caret: 0)
                    }
                } else if focusMatchAfterFilter {
                    focusMatchAfterFilter = false
                    DispatchQueue.main.async { [weak self] in
                        self?.focusFirstMatch()
                    }
                } else if focusAfterSearch {
                    focusAfterSearch = false
                    focusLastRow()
                }
                return
            }
        }
        guard rootChanged else { return }
        hasLoaded = true
        keptCompleted = []
        setSelection(nil)
        focusAfterSearch = false
        let oldRoot = rootID
        let rise = modeChanged || showsToday || !query.isEmpty ? nil : riseStart(to: root)
        if let old = rootID, old != root {
            removePlaceholder(under: old)
        }
        rootID = root
        if !showsToday, store.outline.children(of: root).isEmpty {
            // There is always a row to type into.
            store.update(undo: .none) { $0.insert(parent: root) }
        }
        reload(everyRow: true)
        // Another page starts at its header, wherever the last one was scrolled to.
        scrollToTop()
        if let rise {
            self.rise(from: rise, leaving: oldRoot)
        }
        let wanted = focusAfterZoom
        focusAfterZoom = nil
        // Coming back from Today, the caret returns to the task it was in.
        let returning = modeChanged && !showsToday ? rows.first { $0.id == lastFocusedID } : nil
        let match = focusMatchAfterFilter ? rows.first { store.outline.matches($0.id, search) } : nil
        focusMatchAfterFilter = false
        if let target = rows.first(where: { $0.id == wanted }) ?? match ?? returning ?? rows.first {
            let atStart = target.id == wanted || (match == nil && returning == nil)
            let caret = atStart ? 0 : store.outline[target.id]?.text.utf16.count ?? 0
            // The view is not in a window yet on the first pass.
            DispatchQueue.main.async { [weak self] in
                self?.focus(target.id, caret: caret)
            }
        }
    }

    /// Zooming into a bullet with no children adds an empty row to type into.
    /// If it is still empty on the way out, it goes again.
    private func removePlaceholder(under id: UUID) {
        let children = store.outline.children(of: id)
        guard children.count == 1, let only = children.first,
              only.text.isEmpty, only.note.isEmpty, !store.outline.hasChildren(only.id) else { return }
        store.update(undo: .none) { $0.delete(only.id) }
    }

    /// Puts the caret back in the row it was last in, or in the first row.
    private func focusLastRow() {
        guard let target = rows.first(where: { $0.id == lastFocusedID }) ?? rows.first else { return }
        let caret = lastFocusedID == target.id ? store.outline[target.id]?.text.utf16.count ?? 0 : 0
        DispatchQueue.main.async { [weak self] in
            self?.focus(target.id, caret: caret)
        }
    }

    /// The palette closed without sending the caret anywhere, so it goes back
    /// where it was, or failing that to the row it was last in.
    private func restoreFocus(_ focus: EditorFocus?) {
        if selection != nil {
            tableView.window?.makeFirstResponder(tableView)
            return
        }
        if let focus, isOnPage(focus) {
            self.focus(focus.id, caret: focus.caret, inNote: focus.inNote)
        } else if let target = rows.first(where: { $0.id == lastFocusedID }) ?? rows.first {
            self.focus(target.id, caret: store.outline[target.id]?.text.utf16.count ?? 0)
        }
    }

    /// A filter is about to be set. If it is the one already showing there is
    /// no update to wait for.
    private func filterWillApply(_ query: String) {
        if hasLoaded, !showsToday, query == self.query {
            focusFirstMatch()
        } else {
            focusMatchAfterFilter = true
        }
    }

    /// The window is about to show the row `id`, zoomed into `root`. If that
    /// changes nothing there is no update to wait for.
    private func willJump(to id: UUID, root: UUID?) {
        if hasLoaded, !showsToday, query.isEmpty, root == rootID {
            focus(id, caret: 0)
        } else {
            focusAfterZoom = id
        }
    }

    /// Puts the caret at the end of the first row that matches the filter.
    private func focusFirstMatch() {
        let match = rows.first { store.outline.matches($0.id, search) }
        guard let target = match ?? rows.first else { return }
        focus(target.id, caret: store.outline[target.id]?.text.utf16.count ?? 0)
    }

    private func searchEnded() {
        if search.isEmpty {
            focusLastRow()
        } else {
            // The rows come back on the next update, once the query is cleared.
            focusAfterSearch = true
        }
    }

    /// Keeps the empty note under the title, at the left of the centred column.
    /// The scroll view is sized by SwiftUI, so this is set by hand.
    private func placeEmptyLabel() {
        let inset = max(0, floor((scrollView.bounds.width - RowStyle.columnWidth) / 2))
        let top = scrollView.contentInsets.top + 4
        let y: CGFloat = scrollView.isFlipped ? top : scrollView.bounds.height - top - emptyLabel.frame.height
        emptyLabel.setFrameOrigin(NSPoint(x: inset + 35, y: y))
    }

    /// A new day: "Today" and "Tomorrow" read differently on every row, and
    /// the Today list has other tasks in it.
    private func dayChanged() {
        guard hasLoaded else { return }
        let focus = currentFocus()
        reload(everyRow: true)
        if selection != nil { return }
        if let focus {
            self.focus(focus.id, caret: focus.caret, inNote: focus.inNote)
        }
    }

    /// Runs a menu command on the selected rows, or on the row that has the caret.
    func performOnFocusedRow(_ command: RowCommand) {
        if selection != nil {
            performOnSelection(command)
            return
        }
        if store.pageNoteCaret?() != nil {
            // The caret is in the note of the bullet the window is zoomed into.
            if command == .zoomOut {
                zoomOut()
            } else if command == .toggleNote {
                store.leavePageNote?()
            }
            return
        }
        guard let textView = tableView.window?.firstResponder as? RowTextView,
              let cell = textView.superview as? RowCellView else { return }
        _ = rowCell(cell, perform: command)
    }

    // MARK: Table

    func numberOfRows(in tableView: NSTableView) -> Int {
        rows.count
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard rows.indices.contains(row), let node = store.outline[rows[row].id] else { return nil }
        let cell = reusableCell()
        cell.identifier = RowCellView.reuseIdentifier
        cell.delegate = self
        cell.rowTextView.outlineUndoManager = store.undoManager
        configure(cell, node: node, row: row)
        return cell
    }

    /// A cell the table has put aside, or one kept from a list that got
    /// shorter, or a new one. A new cell is the costly kind: it builds a text view.
    private func reusableCell() -> RowCellView {
        if let cell = tableView.makeView(withIdentifier: RowCellView.reuseIdentifier, owner: self) as? RowCellView {
            spareCells.removeAll { $0 === cell }
            return cell
        }
        while let cell = spareCells.popLast() {
            if cell.superview == nil {
                return cell
            }
        }
        return RowCellView()
    }

    /// Shows a list that has little or nothing in common with `old`: another
    /// root, another search. Starting the table over would take every row on
    /// screen apart and build it again, which costs far more than the search
    /// itself. So the rows stay where they are and are given new content,
    /// and only the difference in length is added or taken away at the end.
    private func replaceRows(from old: [Outline.Row]) {
        // A row with the caret would go on taking keys for another bullet.
        if let textView = tableView.window?.firstResponder as? RowTextView, textView.isDescendant(of: tableView) {
            tableView.window?.makeFirstResponder(nil)
        }
        let kept = min(old.count, rows.count)
        if old.count != rows.count {
            var leaving: [RowCellView] = []
            if old.count > kept {
                tableView.enumerateAvailableRowViews { rowView, row in
                    if row >= kept, let cell = rowView.view(atColumn: 0) as? RowCellView {
                        leaving.append(cell)
                    }
                }
            }
            tableView.beginUpdates()
            tableView.removeRows(at: IndexSet(integersIn: kept..<old.count), withAnimation: [])
            tableView.insertRows(at: IndexSet(integersIn: kept..<rows.count), withAnimation: [])
            tableView.endUpdates()
            // The cells of the rows that went are kept for the next longer list.
            for cell in leaving where spareCells.count < 80 && tableView.row(for: cell) < 0 {
                cell.removeFromSuperview()
                spareCells.append(cell)
            }
        }
        reconfigureRowsOnScreen()
    }

    @discardableResult
    private func configure(_ cell: RowCellView, node: OutlineNode, row: Int) -> Bool {
        let meta = meta(for: node)
        mark(cell, id: node.id, row: row)
        if showsToday {
            // A flat list: no arrow to collapse, and the path stands in for the indent.
            let path = store.outline.breadcrumb(of: node.id)
            return cell.configure(
                node: node,
                depth: 0,
                hasChildren: false,
                meta: meta,
                sectionTitle: sectionTitles[node.id],
                sectionCount: sectionCounts[node.id],
                sectionIsUrgent: sectionTitles[node.id] == "OVERDUE",
                crumb: path.isEmpty ? nil : path.joined(separator: " › "),
                isNoteOpen: node.id == openNoteID
            )
        }
        return cell.configure(
            node: node,
            depth: rows[row].depth,
            hasChildren: store.outline.hasChildren(node.id),
            meta: meta,
            search: search,
            isContext: !search.isEmpty && !keptWhileSearching.contains(node.id)
                && !store.outline.matches(node.id, search),
            isNoteOpen: node.id == openNoteID,
            hasGapAbove: hasGapAbove(row: row),
            isFirstChild: row > 0 && rows[row - 1].depth < rows[row].depth,
            nextDepth: row + 1 < rows.count ? rows[row + 1].depth : 0
        )
    }

    /// Whether a top-level row starts a group of rows or comes right after
    /// one. Leaving room there shows where each group begins and ends.
    private func hasGapAbove(row: Int) -> Bool {
        guard row > 0, rows[row].depth == 0 else { return false }
        let previous = rows[row - 1]
        return store.outline.hasChildren(rows[row].id) || previous.depth > 0 || store.outline.hasChildren(previous.id)
    }

    /// Where a caret ends up once `removed` has been cut from the text.
    private static func caret(_ caret: Int, afterRemoving removed: Range<Int>?) -> Int {
        guard let removed, caret > removed.lowerBound else { return caret }
        return caret >= removed.upperBound ? caret - removed.count : removed.lowerBound
    }

    private static let dueFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.setLocalizedDateFormatFromTemplate("EEE d MMM")
        return formatter
    }()

    /// The note at a row's right edge: a task's due date, then progress through
    /// the tasks under it or the number of children a collapsed row hides.
    private func meta(for node: OutlineNode) -> RowMeta {
        var meta = RowMeta()
        if node.kind == .task, !node.isCompleted, let due = node.dueDate {
            let calendar = Calendar.current
            if calendar.isDateInToday(due) {
                meta.due = RowMeta.Due(text: "Today", tone: .today)
            } else if calendar.isDateInTomorrow(due) {
                meta.due = RowMeta.Due(text: "Tomorrow", tone: .later)
            } else {
                // Due today is not late yet.
                let isLate = due < calendar.startOfDay(for: Date())
                meta.due = RowMeta.Due(text: Self.dueFormatter.string(from: due), tone: isLate ? .late : .later)
            }
        }
        if progressVersion != store.version {
            progressVersion = store.version
            progressCache.removeAll(keepingCapacity: true)
        }
        let progress = store.outline.taskProgress(under: node.id, cache: &progressCache)
        if progress.total > 0 {
            meta.progress = (progress.completed, progress.total)
        } else if node.isCollapsed, store.outline.hasChildren(node.id) {
            meta.hiddenCount = store.outline.childCount(of: node.id)
        }
        return meta
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        false
    }

    /// Shows the outline as it is now. The table is told only which rows
    /// came and went, so it keeps the rows and heights it already has.
    /// `everyRow` is for a new root or a new search, where the list is another one.
    func reload(focus id: UUID? = nil, caret: Int = 0, inNote: Bool = false, everyRow: Bool = false) {
        let old = rows
        sectionTitles = [:]
        sectionCounts = [:]
        if showsToday {
            let due = store.outline.dueTasks(keeping: keptInToday)
            keptInToday.formUnion(due.all)
            rows = due.all.map { Outline.Row(id: $0, depth: 0) }
            if let first = due.overdue.first {
                sectionTitles[first] = "OVERDUE"
                sectionCounts[first] = due.overdue.count { store.outline[$0]?.isCompleted == false }
            }
            if let first = due.today.first {
                sectionTitles[first] = "TODAY"
                sectionCounts[first] = due.today.count { store.outline[$0]?.isCompleted == false }
            }
        } else if search.isEmpty {
            rows = withoutCompleted(store.outline.visibleRows(root: rootID), since: everyRow ? [] : old)
        } else {
            if let id {
                keptWhileSearching.insert(id)
            }
            let found = store.outline.search(root: rootID, matching: search, keeping: keptWhileSearching)
            rows = found.rows
            // The search bar shows the count, so it need not search again.
            store.noteMatchCount(found.matchCount, root: rootID, matching: search)
        }
        updateHighlight()
        emptyLabel.isHidden = !(showsToday && rows.isEmpty)
        placeEmptyLabel()
        if everyRow {
            replaceRows(from: old)
        } else {
            applyChanges(from: old)
        }
        if let id {
            focus(id, caret: caret, inNote: inNote)
        }
    }

    /// Leaves finished tasks out, with the rows under them, if Settings says
    /// so. A search still finds them.
    private func withoutCompleted(_ all: [Outline.Row], since old: [Outline.Row]) -> [Outline.Row] {
        guard AppSettings.shared.completedTasks == .hide else { return all }
        for row in old where store.outline[row.id]?.isCompleted == true {
            keptCompleted.insert(row.id)
        }
        var shown: [Outline.Row] = []
        var hiddenDepth: Int?
        for row in all {
            if let depth = hiddenDepth {
                if row.depth > depth { continue }
                hiddenDepth = nil
            }
            if store.outline[row.id]?.isCompleted == true, !keptCompleted.contains(row.id) {
                hiddenDepth = row.depth
                continue
            }
            shown.append(row)
        }
        // A page with nothing left to do still needs a row to type into.
        return shown.isEmpty ? all : shown
    }

    /// Set as a row is folded or opened, for the change that follows.
    var slidesNextChange = false
    /// Set before a change the rows should not glide to, such as a drop: the
    /// rows were already carried to where they land.
    var jumpsNextChange = false

    /// Brings the table from `old` to `rows`. An edit changes one run of rows
    /// and leaves the rows before and after it alone, so that run is taken
    /// out and the run that replaces it is put in.
    private func applyChanges(from old: [Outline.Row]) {
        let moves = tableView.window != nil && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let slides = slidesNextChange && moves
        let glides = moves && !jumpsNextChange
        slidesNextChange = false
        jumpsNextChange = false
        let shared = min(old.count, rows.count)
        var prefix = 0
        while prefix < shared, old[prefix].id == rows[prefix].id {
            prefix += 1
        }
        var suffix = 0
        while suffix < shared - prefix, old[old.count - 1 - suffix].id == rows[rows.count - 1 - suffix].id {
            suffix += 1
        }
        let removed = prefix..<(old.count - suffix)
        let inserted = prefix..<(rows.count - suffix)

        // Swapping one long run for another costs more than rewriting the rows in place.
        guard min(removed.count, inserted.count) <= 200 else {
            replaceRows(from: old)
            return
        }
        if slides, removed.isEmpty != inserted.isEmpty {
            fold(removed: removed, inserted: inserted)
        } else if glides, let steps = Self.trades(from: old[removed], to: rows[inserted]) {
            // Rows that only changed places slide past each other.
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.2
                context.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.8, 0.2, 1)
                tableView.beginUpdates()
                for step in steps {
                    tableView.moveRow(at: step.from, to: step.to)
                }
                tableView.endUpdates()
            }
        } else if !removed.isEmpty || !inserted.isEmpty {
            // One row that comes or goes: the rows below make room for it, or close up.
            let isOne = glides && removed.count + inserted.count == 1
            NSAnimationContext.runAnimationGroup { context in
                context.duration = isOne ? 0.14 : 0
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                tableView.beginUpdates()
                tableView.removeRows(at: IndexSet(integersIn: removed), withAnimation: isOne ? .effectFade : [])
                tableView.insertRows(at: IndexSet(integersIn: inserted), withAnimation: isOne ? .effectFade : [])
                tableView.endUpdates()
            }
            if isOne, let row = inserted.first {
                (tableView.view(atColumn: 0, row: row, makeIfNecessary: false) as? RowCellView)?.springBullet()
            }
        }
        reconfigureRowsOnScreen()
    }

    /// Children slide under their parent as it folds, and out as it opens.
    /// They go one after another from the bottom and come back from the top,
    /// so the fold reads as a direction.
    private func fold(removed: Range<Int>, inserted: Range<Int>) {
        let duration = 0.22
        func cells(in range: Range<Int>) -> [RowCellView] {
            range.compactMap { tableView.view(atColumn: 0, row: $0, makeIfNecessary: false) as? RowCellView }
        }
        /// The time between one row and the next, which shrinks so that many rows still fit.
        func step(_ count: Int) -> CFTimeInterval {
            min(0.03, (duration - 0.14) / Double(max(count - 1, 1)))
        }
        let leaving = cells(in: removed)
        for (index, cell) in leaving.enumerated() {
            cell.cascade(delay: step(leaving.count) * Double(leaving.count - 1 - index), isLeaving: true)
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = duration
            context.timingFunction = CAMediaTimingFunction(controlPoints: 0.3, 0.7, 0.2, 1)
            tableView.beginUpdates()
            tableView.removeRows(at: IndexSet(integersIn: removed), withAnimation: .slideUp)
            tableView.insertRows(at: IndexSet(integersIn: inserted), withAnimation: .slideDown)
            tableView.endUpdates()
        } completionHandler: {
            MainActor.assumeIsolated {
                leaving.forEach { $0.endCascade() }
            }
        }
        let arriving = cells(in: inserted)
        for (index, cell) in arriving.enumerated() {
            cell.cascade(delay: 0.04 + step(arriving.count) * Double(index), isLeaving: false)
        }
    }

    /// The moves that turn one run of rows into another with the same rows in
    /// it, each given as the table counts rows while the moves are made.
    /// Nil if the runs differ in more than their order.
    private static func trades(
        from old: ArraySlice<Outline.Row>, to new: ArraySlice<Outline.Row>
    ) -> [(from: Int, to: Int)]? {
        guard old.count == new.count, old.count > 1, old.count <= 60 else { return nil }
        var order = old.map(\.id)
        guard Set(order) == Set(new.map(\.id)) else { return nil }
        var steps: [(from: Int, to: Int)] = []
        for (index, row) in new.enumerated() where order[index] != row.id {
            guard let found = order[index...].firstIndex(of: row.id) else { return nil }
            order.insert(order.remove(at: found), at: index)
            steps.append((old.startIndex + found, old.startIndex + index))
        }
        return steps
    }

    /// A row that stayed may still look different: its text, its depth, its
    /// checkbox, or the task count of a row above the edit. Only rows that
    /// have a view need a look.
    /// `animated` lets the rows below glide when a note opens or closes.
    private func reconfigureRowsOnScreen(animated: Bool = false) {
        var changed = IndexSet()
        tableView.enumerateAvailableRowViews { rowView, row in
            guard rows.indices.contains(row), let node = store.outline[rows[row].id],
                  let cell = rowView.view(atColumn: 0) as? RowCellView else { return }
            if configure(cell, node: node, row: row) {
                changed.insert(row)
            }
        }
        if !changed.isEmpty {
            // The table measures the rows at once, and a text view's new
            // height reaches its constraints only in this pass.
            tableView.updateConstraintsForSubtreeIfNeeded()
            let glides = animated && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            NSAnimationContext.runAnimationGroup { context in
                context.duration = glides ? 0.22 : 0
                context.timingFunction = CAMediaTimingFunction(controlPoints: 0.3, 0.7, 0.2, 1)
                tableView.noteHeightOfRows(withIndexesChanged: changed)
            }
        }
    }

    /// The index of the row for a node. An edit leaves the caret near where
    /// it was, so the rows around the last one found are tried before the
    /// whole list is searched.
    func rowIndex(of id: UUID) -> Int? {
        for offset in 0...64 {
            let after = rowHint + offset
            if rows.indices.contains(after), rows[after].id == id {
                rowHint = after
                return after
            }
            let before = rowHint - offset
            if offset > 0, rows.indices.contains(before), rows[before].id == id {
                rowHint = before
                return before
            }
        }
        guard let found = rows.firstIndex(where: { $0.id == id }) else { return nil }
        rowHint = found
        return found
    }

    /// The index of the row a cell shows. The table knows where its cells are.
    private func rowIndex(of cell: RowCellView) -> Int? {
        guard let id = cell.nodeID else { return nil }
        let row = tableView.row(for: cell)
        if rows.indices.contains(row), rows[row].id == id {
            rowHint = row
            return row
        }
        return rowIndex(of: id)
    }

    /// Puts the caret in a row's text, or in its note, which opens it.
    func focus(_ id: UUID, caret: Int, inNote: Bool = false) {
        if inNote, id == rootID, !showsToday {
            store.focusPageNote?(caret)
            return
        }
        guard let row = rowIndex(of: id) else { return }
        if inNote, openNoteID != id {
            openNoteID = id
            reconfigureRowsOnScreen(animated: true)
        }
        tableView.scrollRowToVisible(row)
        guard let cell = tableView.view(atColumn: 0, row: row, makeIfNecessary: true) as? RowCellView else {
            return
        }
        guard let textView = inNote ? cell.noteTextView : cell.rowTextView else { return }
        tableView.window?.makeFirstResponder(textView)
        let length = (textView.string as NSString).length
        textView.setSelectedRange(NSRange(location: min(max(caret, 0), length), length: 0))
    }

    /// Whether the caret can go back to where `focus` says.
    private func isOnPage(_ focus: EditorFocus) -> Bool {
        rowIndex(of: focus.id) != nil || (focus.inNote && focus.id == rootID && !showsToday)
    }

    // MARK: Undo

    private func currentFocus() -> EditorFocus? {
        if let selection {
            return EditorFocus(id: selection.head, caret: 0)
        }
        if let caret = store.pageNoteCaret?(), let rootID {
            return EditorFocus(id: rootID, caret: caret, inNote: true)
        }
        guard let textView = tableView.window?.firstResponder as? RowTextView,
              let id = (textView.superview as? RowCellView)?.nodeID else { return nil }
        return EditorFocus(id: id, caret: textView.selectedRange().location, inNote: textView.isNote)
    }

    /// Undo or redo replaced the outline, so redraw it and put the caret back.
    private func didRestore(focus: EditorFocus?) {
        if let root = rootID, store.outline[root] == nil {
            rootID = nil
        }
        let root = rootID
        if store.outline.children(of: root).isEmpty {
            store.update(undo: .none) { $0.insert(parent: root) }
        }
        reload()
        if let focus, isOnPage(focus) {
            self.focus(focus.id, caret: focus.caret, inNote: focus.inNote)
        } else if let first = rows.first {
            self.focus(first.id, caret: 0)
        }
    }

    /// Another device changed the outline. The page stays where it is, and the
    /// caret stays put unless its row is gone.
    private func didChangeRemotely(focus: EditorFocus?) {
        if let root = rootID, store.outline[root] == nil {
            rootID = nil
            keptWhileSearching = []
        }
        let root = rootID
        if !showsToday, store.outline.children(of: root).isEmpty {
            store.update(undo: .none) { $0.insert(parent: root) }
        }
        reload()
        if let picked = selection {
            let isShown = [picked.anchor, picked.head].allSatisfy { rowIndex(of: $0) != nil }
            setSelection(isShown ? picked : nil)
            if isShown { return }
        }
        // With no caret in the outline, something else has the keyboard.
        guard let focus else { return }
        if isOnPage(focus) {
            let now = currentFocus()
            if now?.id != focus.id || now?.inNote != focus.inNote || now?.caret != focus.caret {
                self.focus(focus.id, caret: focus.caret, inNote: focus.inNote)
            }
        } else if let first = rows.first {
            self.focus(first.id, caret: 0)
        }
    }

    // MARK: RowCellDelegate

    func rowCell(_ cell: RowCellView, didChangeText text: String) {
        guard let id = cell.nodeID, let node = store.outline[id] else { return }

        // Dictation, services and accessibility can insert a line break without
        // pressing Return. A row holds one line, so each break starts a new row.
        if showsToday, text.contains(where: \.isNewline) {
            // Today cannot add rows, so pasted or dictated lines join into one.
            let joined = text.split(whereSeparator: \.isNewline).joined(separator: " ")
            store.update { outline in
                outline.setText(joined, for: id)
                outline.applyDueToken(in: id, includingAtEnd: false)
            }
            reload(focus: id, caret: store.outline[id]?.text.utf16.count ?? 0)
            return
        }
        if text.contains(where: \.isNewline) {
            let lines = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map(String.init)
            var caret = cell.rowTextView.selectedRange().location
            var target = EditorFocus(id: id, caret: 0)
            var found = false
            store.update { outline in
                var current = id
                for (index, line) in lines.enumerated() {
                    if index > 0 {
                        current = outline.split(current, atUTF16Offset: outline[current]?.text.utf16.count ?? 0)
                    }
                    outline.setText(line, for: current)
                    let length = line.utf16.count
                    if !found, caret <= length {
                        target = EditorFocus(id: current, caret: caret)
                        found = true
                    }
                    caret -= length + 1
                }
            }
            reload(focus: target.id, caret: target.caret)
            return
        }

        // Typing "[] " at the start of a bullet turns it into a task.
        // "[x] " starts one that is already done.
        if node.kind == .bullet, let prefix = ["[] ", "[ ] ", "[x] ", "[X] "].first(where: text.hasPrefix) {
            let isDone = prefix.lowercased().contains("x")
            store.update {
                $0.setKind(.task, for: id)
                $0.setText(String(text.dropFirst(prefix.count)), for: id)
                if isDone != node.isCompleted {
                    $0.toggleCompleted(id)
                }
            }
            reload(focus: id, caret: 0)
            return
        }

        // A date such as "@fri " typed into a task becomes its due date.
        if node.kind == .task, DueToken.firstMatch(in: text, includingAtEnd: false) != nil {
            let caret = cell.rowTextView.selectedRange().location
            let removed = store.update { outline -> Range<Int>? in
                outline.setText(text, for: id)
                return outline.applyDueToken(in: id, includingAtEnd: false)
            }
            reload(focus: id, caret: Self.caret(caret, afterRemoving: removed))
            return
        }

        store.update(undo: .typing(id)) { $0.setText(text, for: id) }
        measure(cell)
    }

    func rowCell(_ cell: RowCellView, didChangeNote note: String) {
        guard let id = cell.nodeID else { return }
        store.update(undo: .typing(id)) { $0.setNote(note, for: id) }
        measure(cell)
    }

    func rowCellDidClickNote(_ cell: RowCellView) {
        guard let id = cell.nodeID else { return }
        focus(id, caret: .max, inNote: true)
    }

    /// The note shrinks to one line again. Not while the mouse is held down: the
    /// rows would move under it, and the click would select some of them.
    func rowCellDidLeaveNote(_ cell: RowCellView) {
        RunLoop.main.perform(inModes: [.default]) { [weak self] in
            MainActor.assumeIsolated {
                self?.closeNoteIfLeft()
            }
        }
    }

    private func closeNoteIfLeft() {
        guard let openNoteID else { return }
        if let textView = tableView.window?.firstResponder as? RowTextView, textView.isNote,
           (textView.superview as? RowCellView)?.nodeID == openNoteID {
            return
        }
        self.openNoteID = nil
        reconfigureRowsOnScreen(animated: true)
    }

    /// Waits as `rowCellDidLeaveNote` does. The caret can also leave in the
    /// middle of an update of the table.
    func rowCellDidRewrap(_ cell: RowCellView) {
        RunLoop.main.perform(inModes: [.default]) { [weak self, weak cell] in
            MainActor.assumeIsolated {
                guard let self, let cell else { return }
                self.measure(cell)
            }
        }
    }

    /// Fits a row's height to what was just typed in it.
    private func measure(_ cell: RowCellView) {
        let row = tableView.row(for: cell)
        if row >= 0 {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0
                tableView.noteHeightOfRows(withIndexesChanged: IndexSet(integer: row))
            }
        }
    }

    func rowCell(_ cell: RowCellView, perform command: RowCommand) -> Bool {
        guard let id = cell.nodeID, let index = rowIndex(of: cell) else { return false }
        let inNote = cell.noteTextView.map { $0 === tableView.window?.firstResponder } ?? false
        let caret = (inNote ? cell.noteTextView : cell.rowTextView)?.selectedRange().location ?? 0
        let root = rootID

        if inNote {
            switch command {
            case .toggleNote, .mergeBackward, .focusPrevious:
                focus(id, caret: .max)
                return true
            case .focusNext:
                guard index < rows.count - 1 else { return false }
                focus(rows[index + 1].id, caret: 0)
                return true
            default:
                break
            }
        }

        if showsToday {
            switch command {
            case .split:
                // Return accepts a due date that ends the row, as in "Pay rent @mon".
                let removed = store.update { $0.applyDueToken(in: id, includingAtEnd: true) }
                if removed != nil {
                    reload(focus: id, caret: Self.caret(caret, afterRemoving: removed))
                }
                return true
            case .indent, .outdent, .mergeBackward, .moveUp, .moveDown, .collapse, .expand:
                // The list is flat and sorted by date, so it has no structure to change.
                return true
            case .zoomIn:
                focusAfterZoom = id
                store.showOutline(zoomedTo: store.outline[id]?.parentID)
                return true
            case .zoomOut:
                store.toggleToday()
                return true
            default:
                break
            }
        }

        switch command {
        case .split:
            let target = store.update { outline -> UUID in
                // Return also accepts a due date that ends the row, as in "Pay rent @fri".
                if let removed = outline.applyDueToken(in: id, includingAtEnd: true) {
                    return outline.split(id, atUTF16Offset: Self.caret(caret, afterRemoving: removed))
                }
                // Return in an empty row steps out of the list instead of adding to it.
                if outline.exitEmptyRow(id, root: root) {
                    return id
                }
                return outline.split(id, atUTF16Offset: caret)
            }
            reload(focus: target, caret: 0)

        case .indent:
            if store.update({ $0.indent(id) }) {
                reload(focus: id, caret: caret, inNote: inNote)
            }

        case .outdent:
            if store.update({ $0.outdent(id, root: root) }) {
                reload(focus: id, caret: caret, inNote: inNote)
            }

        case .mergeBackward:
            // Backspace at the start of a task takes its checkbox away first.
            if store.update({ $0.makeBullet(id) }) {
                reload(focus: id, caret: 0)
            } else if !search.isEmpty {
                // The row above may be hidden by the search, so nothing is joined.
                break
            } else if let target = store.update({ $0.mergeWithPrevious(id, root: root) }) {
                reload(focus: target.id, caret: target.utf16Offset)
            }

        case .focusPrevious:
            if index == 0, let root, !showsToday {
                // Above the first row is the note of the bullet they are all under.
                focus(root, caret: .max, inNote: true)
                return true
            }
            guard index > 0 else { return false }
            let previous = rows[index - 1].id
            focus(previous, caret: store.outline[previous]?.text.utf16.count ?? 0)

        case .focusNext:
            guard index < rows.count - 1 else { return false }
            focus(rows[index + 1].id, caret: caret)

        case .moveUp:
            if store.update({ $0.moveUp(id) }) {
                reload(focus: id, caret: caret, inNote: inNote)
            }

        case .moveDown:
            if store.update({ $0.moveDown(id) }) {
                reload(focus: id, caret: caret, inNote: inNote)
            }

        case .toggleCompleted:
            store.update { $0.toggleCompleted(id) }
            reload(focus: id, caret: caret, inNote: inNote)

        case .toggleNote:
            focus(id, caret: .max, inNote: true)

        case .cancel:
            guard store.isSearching else { return false }
            store.endSearch()

        case .moveTo:
            store.chooseDestination(for: [id])

        case .selectRow:
            select(RowSelection(id))

        case .selectAllRows:
            selectAllRows()

        case .collapse, .expand:
            guard let node = store.outline[id], store.outline.hasChildren(id),
                  node.isCollapsed != (command == .collapse) else { return true }
            store.update { $0.toggleCollapsed(id) }
            slidesNextChange = true
            reload(focus: id, caret: caret, inNote: inNote)

        case .zoomIn:
            store.zoomRootID = id

        case .zoomOut:
            zoomOut()

        case .deleteRow:
            // The caret goes to the row above, or to the one that moves up.
            let previous = index > 0 ? rows[index - 1].id : nil
            store.update {
                $0.delete(id)
                if $0.children(of: root).isEmpty {
                    $0.insert(parent: root)
                }
            }
            reload()
            if let previous, let node = store.outline[previous] {
                focus(previous, caret: node.text.utf16.count)
            } else if let first = rows.first {
                focus(first.id, caret: 0)
            }
        }
        return true
    }

    private func zoomOut() {
        guard let root = rootID else { return }
        focusAfterZoom = root
        store.zoomRootID = store.outline[root]?.parentID
    }

    func rowCell(_ cell: RowCellView, pasteMultiline text: String) -> Bool {
        // In Today the lines are joined into the row as it is typed into.
        guard !showsToday, let id = cell.nodeID else { return false }
        let selection = cell.rowTextView.selectedRange()
        let range = selection.location..<(selection.location + selection.length)
        guard let target = store.update({ $0.paste(text, into: id, replacingUTF16Range: range) }) else {
            return false
        }
        reload(focus: target.id, caret: target.utf16Offset)
        return true
    }

    func rowCellBreakTypingRun(_ cell: RowCellView) {
        store.breakTypingRun()
    }

    func rowCellDidFocus(_ cell: RowCellView) {
        store.breakTypingRun()
        if let event = NSApp.currentEvent, event.type == .leftMouseDown, event.modifierFlags.contains(.shift) {
            shiftClickAnchor = selection?.anchor ?? lastFocusedID
        } else {
            shiftClickAnchor = nil
        }
        setSelection(nil)
        lastFocusedID = cell.nodeID
        if !search.isEmpty, let id = cell.nodeID {
            keptWhileSearching.insert(id)
        }
    }

    /// Rows that were just added stay listed although they may not match.
    func keepWhileSearching(_ ids: [UUID]) {
        if !search.isEmpty {
            keptWhileSearching.formUnion(ids)
        }
    }

    func rowCell(_ cell: RowCellView, didClickTag name: String) {
        store.toggleTagSearch(name)
    }

    /// The breadcrumb above a row in Today opens the outline at the row's parent.
    func rowCellDidClickCrumb(_ cell: RowCellView) {
        guard let id = cell.nodeID, let node = store.outline[id] else { return }
        focusAfterZoom = id
        store.showOutline(zoomedTo: node.parentID)
    }

    func rowCellTagNames(_ cell: RowCellView) -> [(name: String, count: Int)] {
        store.tagCounts(root: nil)
    }

    func rowCellDidToggleDisclosure(_ cell: RowCellView) {
        guard let id = cell.nodeID else { return }
        store.update { $0.toggleCollapsed(id) }
        slidesNextChange = true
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
