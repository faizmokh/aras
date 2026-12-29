import OutlineCore
import SwiftUI

/// Something the palette can do that is not about one row or tag.
@MainActor
struct PaletteCommand {
    let title: String
    let symbol: String
    var shortcut = ""
    let run: (OutlineStore) -> Void

    /// The commands that make sense right now, in menu order.
    static func all(for store: OutlineStore) -> [PaletteCommand] {
        var commands: [PaletteCommand] = []
        if store.isSearching {
            commands.append(PaletteCommand(title: "Clear Filter", symbol: "xmark.circle", shortcut: "esc") { $0.endSearch() })
        }
        commands.append(
            PaletteCommand(
                title: store.isShowingToday ? "Back to Outline" : "Go to Today",
                symbol: TodaySymbol.name(),
                shortcut: "⌘T"
            ) { $0.toggleToday() }
        )
        if store.zoomRootID != nil, !store.isShowingToday {
            commands.append(PaletteCommand(title: "Go Home", symbol: "house") { $0.zoomRootID = nil })
        }
        commands.append(row("Complete", "checkmark.circle", "⌘↩", .toggleCompleted))
        // The Today list is flat, so there is no structure to change in it.
        if !store.isShowingToday {
            commands += [
                row("Indent", "increase.indent", "⇥", .indent),
                row("Outdent", "decrease.indent", "⇧⇥", .outdent),
                row("Move Up", "arrow.up", "⇧⌘↑", .moveUp),
                row("Move Down", "arrow.down", "⇧⌘↓", .moveDown),
                row("Collapse", "chevron.right", "⌥⌘←", .collapse),
                row("Expand", "chevron.down", "⌥⌘→", .expand),
            ]
        }
        commands += [
            row("Move to…", "arrow.turn.down.right", "⇧⌘M", .moveTo),
            row("Zoom In", "arrow.down.right.and.arrow.up.left", "⌘]", .zoomIn),
            row("Zoom Out", "arrow.up.left.and.arrow.down.right", "⌘[", .zoomOut),
            row("Delete Row", "trash", "⇧⌘⌫", .deleteRow),
        ]
        return commands
    }

    /// A command for the row that has the caret.
    private static func row(_ title: String, _ symbol: String, _ shortcut: String, _ command: RowCommand) -> PaletteCommand {
        PaletteCommand(title: title, symbol: symbol, shortcut: shortcut) { $0.perform(command) }
    }

    /// Whether every word typed is somewhere in the title.
    func matches(_ words: [String]) -> Bool {
        words.allSatisfy { title.localizedStandardContains($0) }
    }
}

/// One line of the palette.
@MainActor
private struct PaletteItem: Identifiable {
    enum Section: String {
        case top = ""
        case recent = "Recent destinations"
        case rows = "Rows"
        case commands = "Commands"
        case tags = "Tags"
    }

    enum Action {
        case filter(String)
        case row(UUID)
        case tag(String)
        case command(PaletteCommand)
        /// The new parent of the rows being moved, or `nil` for the top level.
        case destination(UUID?)
    }

    let id: String
    let section: Section
    let symbol: String
    let title: AttributedString
    var detail = ""
    var shortcut = ""
    let action: Action

    static let rowLimit = 8
    static let tagLimit = 6

    /// What the palette lists for what is typed. `>` lists only commands and
    /// `#` only tags. Anything else looks in rows, commands and tags.
    static func items(for store: OutlineStore) -> [PaletteItem] {
        if !store.movingIDs.isEmpty {
            return destinations(store)
        }
        let query = store.paletteQuery.trimmingCharacters(in: .whitespaces)
        if query.hasPrefix(">") {
            return commands(store, matching: String(query.dropFirst()))
        }
        if query.hasPrefix("#"), !query.contains(where: \.isWhitespace) {
            return tags(store, matching: String(query.dropFirst()), limit: 50)
        }
        if query.isEmpty {
            return commands(store, matching: "") + tags(store, matching: "", limit: tagLimit)
        }

        var items: [PaletteItem] = []
        let search = OutlineSearch(query)
        let count = store.matchCount(root: store.zoomRootID, matching: search)
        if count > 0 {
            items.append(
                PaletteItem(
                    id: "filter",
                    section: .top,
                    symbol: "line.3.horizontal.decrease",
                    title: AttributedString("Filter outline for “\(query)”"),
                    detail: count == 1 ? "1 row" : "\(count) rows",
                    shortcut: "⌘↩",
                    action: .filter(query)
                )
            )
        }
        // Rows are found anywhere in the outline, whatever the window is
        // zoomed into, since choosing one goes to it.
        let outline = store.outline
        for id in outline.firstMatches(matching: search, limit: rowLimit) {
            guard let node = outline[id] else { continue }
            let path = outline.ancestors(of: id).suffix(2).map { String(display($0).characters) }
            items.append(
                PaletteItem(
                    id: "row-\(id)",
                    section: .rows,
                    symbol: "smallcircle.filled.circle",
                    title: display(node, marking: search),
                    detail: noteMatch(node, search) ?? path.joined(separator: " › "),
                    action: .row(id)
                )
            )
        }
        return items + commands(store, matching: query) + tags(store, matching: query, limit: tagLimit)
    }

    /// Where the rows being moved can go. Before anything is typed that is the
    /// last few places used, or the top rows if there are none yet.
    private static func destinations(_ store: OutlineStore) -> [PaletteItem] {
        let outline = store.outline
        let query = store.paletteQuery.trimmingCharacters(in: .whitespaces)
        let search = OutlineSearch(query)
        var section = Section.rows
        var found: [UUID]
        if query.isEmpty {
            found = store.recentDestinations
            section = .recent
            if found.isEmpty {
                section = .rows
                found = outline.children(of: nil).map(\.id)
                    .filter { outline.canMove(store.movingIDs, under: $0) }
                found = Array(found.prefix(rowLimit))
            }
        } else {
            found = outline.destinations(for: store.movingIDs, matching: search, limit: rowLimit)
        }

        var items: [PaletteItem] = []
        let topLevel = "Top level"
        let words = query.split(whereSeparator: \.isWhitespace)
        if outline.canMove(store.movingIDs, under: nil), words.allSatisfy({ topLevel.localizedStandardContains($0) }) {
            items.append(
                PaletteItem(
                    id: "top-level",
                    section: .top,
                    symbol: "house",
                    title: AttributedString(topLevel),
                    action: .destination(nil)
                )
            )
        }
        let rows = found.compactMap { id -> PaletteItem? in
            guard let node = outline[id] else { return nil }
            let path = outline.ancestors(of: id).suffix(2).map { String(display($0).characters) }
            return PaletteItem(
                id: "destination-\(id)",
                section: section,
                symbol: "smallcircle.filled.circle",
                title: display(node, marking: search),
                detail: path.joined(separator: " › "),
                action: .destination(id)
            )
        }
        // Return alone repeats the last destination.
        return query.isEmpty ? rows + items : items + rows
    }

    /// A row's text as one plain line: line breaks become spaces and the
    /// Markdown markers go. What `search` matched is marked.
    private static func display(_ node: OutlineNode, marking search: OutlineSearch? = nil) -> AttributedString {
        var source = node.text.trimmingCharacters(in: .whitespacesAndNewlines)
        if source.isEmpty {
            source = node.note.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard !source.isEmpty else { return AttributedString("Untitled") }
        source = source.split(whereSeparator: \.isNewline).joined(separator: " ")

        var line = AttributedString(source)
        for range in search?.ranges(in: source) ?? [] {
            if let found = Range(range, in: line) {
                // Heavier, not coloured, so a match does not compete with a tag.
                line[found].inlinePresentationIntent = .stronglyEmphasized
            }
        }
        var markers = IndexSet()
        for span in InlineMarkdown.spans(in: source) {
            if case .tag = span.style { continue }
            guard let whole = Range(span.range), let content = Range(span.content) else { continue }
            var around = IndexSet(integersIn: whole)
            around.subtract(IndexSet(integersIn: content))
            markers.formUnion(around)
        }
        // From the end, so the places still to go do not move.
        for marker in markers.rangeView.reversed() {
            if let found = Range(NSRange(marker), in: line) {
                line.removeSubrange(found)
            }
        }
        return line
    }

    /// The part of a row's note that `search` found, if its text alone does
    /// not say why the row is listed.
    private static func noteMatch(_ node: OutlineNode, _ search: OutlineSearch) -> String? {
        guard node.hasNote, !node.text.isEmpty, !search.matches(node.text) else { return nil }
        return InlineMarkdown.plainText(search.preview(of: node.note))
    }

    private static func commands(_ store: OutlineStore, matching text: String) -> [PaletteItem] {
        let words = text.split(whereSeparator: \.isWhitespace).map(String.init)
        return PaletteCommand.all(for: store).filter { $0.matches(words) }.map { command in
            PaletteItem(
                id: "command-\(command.title)",
                section: .commands,
                symbol: command.symbol,
                title: AttributedString(command.title),
                shortcut: command.shortcut,
                action: .command(command)
            )
        }
    }

    private static func tags(_ store: OutlineStore, matching text: String, limit: Int) -> [PaletteItem] {
        let wanted = text.trimmingCharacters(in: .whitespaces)
        return store.tagCounts(root: store.zoomRootID)
            .filter { wanted.isEmpty || $0.name.localizedStandardContains(wanted) }
            .prefix(limit)
            .map { tag in
                var title = AttributedString("#" + tag.name)
                title.foregroundColor = Color.accentColor
                return PaletteItem(
                    id: "tag-\(tag.name)",
                    section: .tags,
                    symbol: "number",
                    title: title,
                    detail: "\(tag.count)",
                    action: .tag(tag.name)
                )
            }
    }
}

/// The command palette: one field that finds rows, filters the outline, picks
/// a tag or runs a command. It floats over the outline.
struct CommandPalette: View {
    @Bindable var store: OutlineStore
    @FocusState private var isFocused: Bool
    @State private var selection = 0
    /// Where the pointer was when the keyboard last chose. The selection
    /// follows the pointer only once it has moved from there, so a list that
    /// scrolls or changes under a still pointer does not take the selection.
    @State private var restingPointer: NSPoint? = NSEvent.mouseLocation

    private var isMoving: Bool { !store.movingIDs.isEmpty }

    private static let rowHeight: CGFloat = 30
    private static let headerHeight: CGFloat = 24
    private static let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)

    var body: some View {
        let items = PaletteItem.items(for: store)
        VStack(spacing: 0) {
            field(items)
            Divider()
            if items.isEmpty {
                Text("No results")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .frame(height: 56)
            } else {
                results(items)
            }
            Divider()
            footer
        }
        .frame(maxWidth: 520)
        .background(.regularMaterial, in: Self.shape)
        .overlay(Self.shape.strokeBorder(.separator))
        .shadow(color: .black.opacity(0.22), radius: 24, y: 10)
        .onChange(of: store.paletteQuery) {
            selection = 0
            restingPointer = NSEvent.mouseLocation
        }
        // The field cannot take the keyboard until it is in the window, which
        // is one turn of the run loop after it appears.
        .task {
            await Task.yield()
            isFocused = true
        }
    }

    private func field(_ items: [PaletteItem]) -> some View {
        HStack(spacing: 10) {
            if isMoving {
                Text(store.movingIDs.count == 1 ? "Move 1 row to" : "Move \(store.movingIDs.count) rows to")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                    .fixedSize()
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Color.accentColor.opacity(0.15), in: RoundedRectangle(cornerRadius: 6))
            } else {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
            }
            TextField(isMoving ? "Search destinations" : "Search rows, tags and commands", text: $store.paletteQuery)
                .textFieldStyle(.plain)
                .focused($isFocused)
                .onSubmit {
                    if items.indices.contains(selection) {
                        run(items[selection])
                    }
                }
                .onExitCommand { store.closePalette() }
                .onKeyPress(.downArrow) {
                    selection = min(selection + 1, max(items.count - 1, 0))
                    restingPointer = NSEvent.mouseLocation
                    return .handled
                }
                .onKeyPress(.upArrow) {
                    selection = max(selection - 1, 0)
                    restingPointer = NSEvent.mouseLocation
                    return .handled
                }
            Keycap("esc")
        }
        .font(.system(size: 16))
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
    }

    private func results(_ items: [PaletteItem]) -> some View {
        let headers = items.indices.count { startsSection(items, at: $0) }
        let height = CGFloat(items.count) * Self.rowHeight + CGFloat(headers) * Self.headerHeight + 12
        return ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                        if startsSection(items, at: index) {
                            Text(item.section.rawValue)
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 14)
                                .frame(height: Self.headerHeight, alignment: .bottomLeading)
                                .padding(.bottom, 2)
                                .frame(height: Self.headerHeight)
                        }
                        line(item, isSelected: index == selection)
                            .id(item.id)
                            .onContinuousHover { phase in
                                guard case .active = phase, NSEvent.mouseLocation != restingPointer else { return }
                                restingPointer = nil
                                if selection != index {
                                    selection = index
                                }
                            }
                    }
                }
                .padding(.vertical, 6)
            }
            // Shorter than this in a window too small to hold it.
            .frame(maxHeight: min(height, 330))
            .onChange(of: selection) {
                if items.indices.contains(selection) {
                    proxy.scrollTo(items[selection].id)
                }
            }
        }
    }

    private func startsSection(_ items: [PaletteItem], at index: Int) -> Bool {
        let section = items[index].section
        return section != .top && (index == 0 || items[index - 1].section != section)
    }

    private func line(_ item: PaletteItem, isSelected: Bool) -> some View {
        HStack(spacing: 10) {
            Image(systemName: item.symbol)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .frame(width: 18)
            Text(item.title)
                .lineLimit(1)
                .layoutPriority(1)
            Spacer(minLength: 8)
            if !item.detail.isEmpty {
                Text(item.detail)
                    .font(.system(size: 12).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.head)
            }
            if !item.shortcut.isEmpty {
                Keycap(item.shortcut)
            }
        }
        .font(.system(size: 13))
        .padding(.horizontal, 8)
        .frame(height: Self.rowHeight)
        .background(
            isSelected ? Color.accentColor.opacity(0.14) : .clear,
            in: RoundedRectangle(cornerRadius: 7, style: .continuous)
        )
        .padding(.horizontal, 6)
        .contentShape(Rectangle())
        .onTapGesture { run(item) }
    }

    private var footer: some View {
        HStack(spacing: 14) {
            Text("↑↓ Navigate")
            if isMoving {
                Text("↩ Move here")
                Spacer()
            } else {
                Text("↩ Open")
                Text("⌘↩ Filter")
                Spacer()
                Text("> Commands")
                Text("# Tags")
            }
        }
        .font(.system(size: 11))
        .foregroundStyle(.tertiary)
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
    }

    private func run(_ item: PaletteItem) {
        switch item.action {
        case .filter(let query):
            store.applyFilter(query)
        case .tag(let name):
            store.applyFilter("#" + name)
        case .row(let id):
            store.jump(to: id)
        case .destination(let id):
            store.moveChosenRows(to: id, title: String(item.title.characters))
        case .command(let command):
            // The caret goes back to its row first, since most commands act
            // on that row.
            store.closePalette()
            command.run(store)
        }
    }
}

/// The keys of a shortcut, set in a key.
struct Keycap: View {
    let keys: String

    init(_ keys: String) {
        self.keys = keys
    }

    var body: some View {
        Text(keys)
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(.separator))
    }
}
