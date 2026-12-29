import OutlineCore
import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    let store: OutlineStore
    let sync: CloudSync
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The Today button's icon: a calendar page with today's date on it.
    @State private var todaySymbol = TodaySymbol.name()
    @State private var isTodayHovered = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if hasBanner {
                // Keeps a banner or the filter clear of the toolbar items.
                Color.clear.frame(height: Self.titleBarHeight)
            }
            StorageWarnings(store: store)
            if store.isSearching, !hasHeader {
                FilterPill(store: store)
                    .transition(.offset(y: -6).combined(with: .opacity))
            }
            OutlineEditor(
                store: store,
                rootID: store.zoomRootID,
                query: store.searchQuery,
                showsToday: store.isShowingToday,
                // With nothing above them, the rows start where a page header would.
                topInset: hasBanner || hasHeader ? 8 : Self.titleBarHeight + PageHeader.top,
                // Part of the page: it scrolls away with the rows.
                header: hasHeader
                    ? AnyView(ScrollingHeader(store: store, topRoom: hasBanner ? 0 : Self.titleBarHeight))
                    : nil
            )
            // Rows keep the fonts and sizes they were built with, so a change
            // in Settings builds the editor again.
            .id(AppSettings.shared.styleVersion)
            .overlay(alignment: .bottom) {
                ZStack {
                    if let notice = store.moveNotice {
                        MoveNoticeView(store: store, notice: notice)
                            // Rises into place and fades away where it is.
                            .transition(.asymmetric(
                                insertion: .offset(y: 8).combined(with: .opacity),
                                removal: .opacity
                            ))
                    }
                }
                .animation(
                    reduceMotion
                        ? nil
                        : store.moveNotice == nil ? .easeOut(duration: 0.15) : .spring(response: 0.3, dampingFraction: 0.8),
                    value: store.moveNotice?.id
                )
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: store.isSearching)
        // A warning pushes the rows down. It does not jump in over them.
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: warnings)
        // The window has no bar: the outline runs to its top edge, and the
        // traffic lights and the Today button float over it.
        .ignoresSafeArea(.container, edges: .top)
        .toolbar(removing: .title)
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        .toolbar {
            ToolbarSpacer(.flexible)
            if SyncStatusButton.isShown(for: sync.status) {
                ToolbarItem(placement: .primaryAction) {
                    SyncStatusButton(sync: sync)
                }
                .sharedBackgroundVisibility(.hidden)
            }
            ToolbarItem(placement: .primaryAction) {
                TodayButton(store: store, symbol: todaySymbol, isHovered: $isTodayHovered)
            }
            // The button brings its own glass, larger than the toolbar's.
            .sharedBackgroundVisibility(.hidden)
        }
        .frame(minWidth: 480, minHeight: 360)
        .background(Color(nsColor: .textBackgroundColor))
        .overlay(alignment: .topTrailing) {
            // In the page, as the toolbar would clip it.
            TodayHint(isShowingToday: store.isShowingToday, isHovered: isTodayHovered)
        }
        .overlay {
            ZStack(alignment: .top) {
                if store.isPaletteOpen {
                    // Dims the outline a little and closes the palette on a click outside it.
                    Color.black.opacity(0.06)
                        .contentShape(Rectangle())
                        .onTapGesture { store.closePalette() }
                        .transition(.opacity)
                    CommandPalette(store: store)
                        .id(store.paletteOpenings)
                        .padding(.top, 44)
                        .padding(.horizontal, 24)
                        .padding(.bottom, 24)
                        // Settles into place, and fades out faster than it came.
                        .transition(.asymmetric(
                            insertion: .scale(scale: 0.98, anchor: .top).combined(with: .opacity),
                            removal: .opacity
                        ))
                }
            }
            .animation(
                reduceMotion ? nil : .easeOut(duration: store.isPaletteOpen ? 0.14 : 0.09), value: store.isPaletteOpen
            )
        }
        .sheet(isPresented: Bindable(store).isChoosingBackup) {
            BackupChooser(store: store)
        }
        .onAppear {
            AppSettings.shared.applyTheme()
            store.updateDockBadge()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
            store.saveNow()
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged).receive(on: RunLoop.main)) { _ in
            store.dayChanged()
            todaySymbol = TodaySymbol.name()
        }
    }

    /// The strip at the top of the window that the traffic lights and the Today button sit in.
    private static let titleBarHeight: CGFloat = 28

    private var hasHeader: Bool { store.isShowingToday || store.zoomRootID != nil }
    private var warnings: [Bool] { [store.loadProblem != nil, store.backupError != nil, store.saveError != nil] }
    /// Whether something stays put above the outline: a warning, or the filter of a page with no header.
    private var hasBanner: Bool {
        (store.isSearching && !hasHeader) || store.loadProblem != nil || store.backupError != nil
            || store.saveError != nil
    }
}

/// Switches between the outline and the Today list. Its glass is tinted while Today shows.
private struct TodayButton: View {
    let store: OutlineStore
    let symbol: String
    @Binding var isHovered: Bool
    @Environment(\.appearsActive) private var appearsActive

    var body: some View {
        Button {
            isHovered = false
            store.toggleToday()
        } label: {
            Image(systemName: symbol)
                .font(.system(size: 16, weight: .medium))
                // A window in the background loses the tint, and white would be lost with it.
                .foregroundStyle(store.isShowingToday && appearsActive ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
                .frame(width: Self.size, height: Self.size)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .glassEffect(
            store.isShowingToday ? .regular.tint(.accentColor).interactive() : .regular.interactive(),
            in: .circle
        )
        .onHover { isHovered = $0 }
        .accessibilityLabel("Today")
        .accessibilityHint("Shows tasks due today or overdue")
        .accessibilityAddTraits(store.isShowingToday ? .isSelected : [])
    }

    static let size: CGFloat = 34
}

/// What the Today button does and its shortcut, shown under it while the pointer rests on it.
private struct TodayHint: View {
    let isShowingToday: Bool
    let isHovered: Bool
    @State private var isShown = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            if isShown {
                HStack(spacing: 6) {
                    Text(isShowingToday ? "Back to Outline" : "Today")
                    Keycap("⌘T")
                }
                .font(.system(size: 12))
                .padding(.leading, 10)
                .padding(.trailing, 7)
                .padding(.vertical, 5)
                .glassEffect(.regular, in: .capsule)
                .transition(.offset(y: reduceMotion ? 0 : -4).combined(with: .opacity))
            }
        }
        .padding(.top, 48)
        .padding(.trailing, 10)
        .ignoresSafeArea(.container, edges: .top)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .task(id: isHovered) {
            // A pointer that only passes over the button does not bring it up.
            if isHovered {
                try? await Task.sleep(for: .milliseconds(250))
                guard !Task.isCancelled else { return }
            }
            withAnimation(.easeOut(duration: 0.12)) { isShown = isHovered }
        }
    }
}

/// The header of the Today list or of a zoomed bullet, with the filter under
/// it. It is shown inside the outline's scroll view, above the first row.
private struct ScrollingHeader: View {
    let store: OutlineStore
    /// Room above the header, which keeps it clear of the toolbar items.
    let topRoom: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Color.clear.frame(height: topRoom)
            if store.isShowingToday {
                TodayHeader(store: store)
            } else {
                ZoomHeader(store: store)
            }
            if store.isSearching {
                // Under the page header, as part of it.
                FilterPill(store: store, joinsHeader: true)
                    .transition(.offset(y: -6).combined(with: .opacity))
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: store.isSearching)
    }
}

/// Where rows were just sent, with a button to bring them back. It goes away
/// by itself, or as soon as the outline changes.
private struct MoveNoticeView: View {
    let store: OutlineStore
    let notice: MoveNotice

    var body: some View {
        HStack(spacing: 12) {
            Text(notice.text)
                .lineLimit(1)
            Divider()
                .frame(height: 14)
            Button {
                store.undoManager.undo()
            } label: {
                HStack(spacing: 6) {
                    Text("Undo")
                        .fontWeight(.medium)
                        .foregroundStyle(Color.accentColor)
                    Keycap("⌘Z")
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .font(.system(size: 13))
        .padding(.leading, 14)
        .padding(.trailing, 10)
        .padding(.vertical, 7)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(.separator))
        .shadow(color: .black.opacity(0.15), radius: 10, y: 4)
        .padding(16)
        .task(id: notice.id) {
            AccessibilityNotification.Announcement(notice.text).post()
            try? await Task.sleep(for: .seconds(6))
            if !Task.isCancelled {
                store.dismissMoveNotice()
            }
        }
    }
}

/// Warnings about reading or saving the outline file, shown above the outline.
private struct StorageWarnings: View {
    let store: OutlineStore

    var body: some View {
        if let problem = store.loadProblem {
            if let backup = problem.backupURL {
                banner(
                    "Aras could not read your outline.",
                    "It started a new one and kept the old file as \(backup.lastPathComponent)."
                ) {
                    Button("Restore from Backup…") { store.chooseBackup() }
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([backup]) }
                    Button("Dismiss") { store.dismissLoadProblem() }
                }
            } else {
                banner(
                    "Aras could not read your outline.",
                    "Changes will not be saved, so the existing file is not replaced."
                ) {
                    Button("Show in Finder") { NSWorkspace.shared.open(store.storageFolderURL) }
                }
            }
        }
        if let error = store.backupError {
            banner("Aras could not make a backup.", "Your outline is saved. \(error)") {
                Button("Dismiss") { store.dismissBackupError() }
            }
        }
        if let error = store.saveError {
            banner("Aras could not save your outline.", "\(error)") {
                Button("Try Again") { store.saveNow() }
            }
        }
    }

    /// `lead` says what happened and `reason` what it means or why.
    private func banner(_ lead: String, _ reason: String, @ViewBuilder actions: () -> some View) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.yellow)
            (Text(lead).fontWeight(.semibold) + Text(" " + reason))
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            actions()
                .controlSize(.small)
        }
        .font(.system(size: 12))
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(.yellow.opacity(0.15))
        .overlay(alignment: .bottom) { Rectangle().fill(.yellow.opacity(0.4)).frame(height: 1) }
        .transition(.opacity)
    }
}

/// What the outline is filtered by, with the number of matches. Clicking it
/// opens the palette to change the filter, and the cross clears it.
private struct FilterPill: View {
    let store: OutlineStore
    /// True under a page header, which it then closes.
    var joinsHeader = false

    var body: some View {
        HStack(spacing: 10) {
            HStack(spacing: 6) {
                Button {
                    store.togglePalette()
                } label: {
                    Text(store.searchQuery)
                        .fontWeight(.medium)
                        .lineLimit(1)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Change the filter (⌘F)")

                Button {
                    store.endSearch()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 8, weight: .bold))
                        .frame(width: 14, height: 14)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Clear the filter (esc)")
                .accessibilityLabel("Clear filter")
            }
            .foregroundStyle(Self.tint)
            .padding(.leading, 10)
            .padding(.trailing, 5)
            .padding(.vertical, 3)
            .background(Color.accentColor.opacity(0.14), in: Capsule())

            Text(matchSummary)
                .font(.system(size: 12).monospacedDigit())
                .foregroundStyle(PageHeader.secondary)

            Spacer(minLength: 8)

            HStack(spacing: 6) {
                Keycap("esc")
                Text("to clear")
            }
            .foregroundStyle(PageHeader.secondary)
            .accessibilityHidden(true)
        }
        .font(.system(size: 12))
        // Lines up with the bullets of the rows below.
        .padding(.horizontal, 31)
        .padding(.top, joinsHeader ? 10 - PageHeader.bottom : 10)
        .padding(.bottom, joinsHeader ? PageHeader.bottom - 8 : 0)
        .frame(maxWidth: RowStyle.columnWidth, alignment: .leading)
        .frame(maxWidth: .infinity)
    }

    private static let tint = Color(nsColor: RowStyle.accentText)

    private var matchSummary: String {
        let count = store.matchCount(root: store.zoomRootID, matching: OutlineSearch(store.searchQuery))
        switch count {
        case 0: return "No matches"
        case 1: return "1 match"
        default: return "\(count) matches"
        }
    }
}

/// What the title of a page is set in, for the Today list and a zoomed bullet alike.
@MainActor
private enum PageHeader {
    static let titleFont = Font.system(size: 28, weight: .bold)
    static let titleTracking: CGFloat = -0.5
    /// Between the breadcrumb, the title and the note.
    static let gap: CGFloat = 6
    /// Room above the breadcrumb, so the page starts clear of the toolbar.
    static let top: CGFloat = 28
    /// Room under the header, which sets it apart from the rows.
    static let bottom: CGFloat = 16
    static let secondary = Color(nsColor: RowStyle.secondaryText)
}

/// The title of the Today list, with a way back to the outline.
private struct TodayHeader: View {
    let store: OutlineStore

    var body: some View {
        // Read so the date below is drawn again when the day changes.
        let _ = store.dayChanges
        VStack(alignment: .leading, spacing: PageHeader.gap) {
            Button {
                store.toggleToday()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "chevron.left").font(.system(size: 8, weight: .semibold))
                    Text(outlineTitle).lineLimit(1)
                }
            }
            .buttonStyle(CrumbStyle())
            .padding(.leading, -CrumbStyle.inset.width)
            .padding(.vertical, -CrumbStyle.inset.height)
            .font(.system(size: 12))
            .foregroundStyle(PageHeader.secondary)

            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("Today")
                    .font(PageHeader.titleFont)
                    .tracking(PageHeader.titleTracking)
                Text(Date.now, format: .dateTime.weekday(.wide).day().month(.wide))
                    .font(.system(size: 13))
                    .foregroundStyle(PageHeader.secondary)
            }
        }
        // Lines up with the bullets of the rows below.
        .padding(.horizontal, 35)
        .padding(.top, PageHeader.top)
        .padding(.bottom, PageHeader.bottom)
        .frame(maxWidth: RowStyle.columnWidth, alignment: .leading)
        .frame(maxWidth: .infinity)
    }

    /// Where the back button leads: the bullet the outline is zoomed into.
    private var outlineTitle: String {
        guard let root = store.zoomRootID, let node = store.outline[root] else { return "Home" }
        return node.text.isEmpty ? "Untitled" : node.text
    }
}

/// The breadcrumb and title of the bullet the window is zoomed into.
private struct ZoomHeader: View {
    let store: OutlineStore
    @State private var isHovered = false
    @State private var isNoteFocused = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if let rootID = store.zoomRootID, let root = store.outline[rootID] {
            VStack(alignment: .leading, spacing: PageHeader.gap) {
                // One page's path and title fade into the next one's.
                ZStack(alignment: .topLeading) {
                    VStack(alignment: .leading, spacing: PageHeader.gap) {
                        HStack(spacing: 0) {
                            crumb("Home", target: nil)
                            ForEach(store.outline.ancestors(of: rootID)) { ancestor in
                                Image(systemName: "chevron.right").font(.system(size: 8, weight: .semibold))
                                crumb(title(of: ancestor), target: ancestor.id)
                            }
                        }
                        // The room each crumb has for its highlight does not move the line.
                        .padding(.leading, -CrumbStyle.inset.width)
                        .padding(.vertical, -CrumbStyle.inset.height)
                        .font(.system(size: 12))
                        .foregroundStyle(PageHeader.secondary)

                        Text(title(of: root))
                            .font(PageHeader.titleFont)
                            .tracking(PageHeader.titleTracking)
                            .lineLimit(2)
                    }
                    .id(rootID)
                    .transition(.opacity)
                }
                .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: rootID)

                PageNote(store: store, id: rootID, note: root.note, isHeaderHovered: isHovered) {
                    isNoteFocused = $0
                }
                // An empty note takes no room until the caret is in it. "Add a
                // note" then shows in the space under the title.
                .padding(.bottom, root.note.isEmpty && !isNoteFocused ? -Self.emptyNoteRoom : 0)
            }
            // Lines up with the bullets of the top-level rows below.
            .padding(.horizontal, 35)
            .padding(.top, PageHeader.top)
            .padding(.bottom, PageHeader.bottom)
            .frame(maxWidth: RowStyle.columnWidth, alignment: .leading)
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
            .onHover { isHovered = $0 }
        }
    }

    /// What a note of one line adds to the header.
    private static var emptyNoteRoom: CGFloat { RowStyle.pageNoteLineHeight + PageHeader.gap }

    private func crumb(_ title: String, target: UUID?) -> some View {
        CrumbButton(store: store, title: title, target: target)
    }

    private func title(of node: OutlineNode) -> String {
        node.text.isEmpty ? "Untitled" : node.text
    }
}

/// A step of the path. Rows dragged onto it move to the end of that bullet,
/// or of the top level for Home.
private struct CrumbButton: View {
    let store: OutlineStore
    let title: String
    let target: UUID?
    @State private var isTargeted = false

    private static let rowDrag = UTType(exportedAs: "com.faizmokh.aras.row-drag")

    var body: some View {
        Button(title) { store.zoomRootID = target }
            .buttonStyle(CrumbStyle())
            .lineLimit(1)
            .background(
                Color.accentColor.opacity(isTargeted && canTake ? 0.2 : 0),
                in: RoundedRectangle(cornerRadius: 5, style: .continuous)
            )
            .onDrop(of: [Self.rowDrag], isTargeted: $isTargeted) { _ in
                store.moveDraggedRows(to: target, title: title)
            }
    }

    private var canTake: Bool {
        !store.draggedIDs.isEmpty && store.outline.canMove(store.draggedIDs, under: target)
    }
}

/// A step of a breadcrumb, which lights up under the pointer to show it can be clicked.
private struct CrumbStyle: ButtonStyle {
    /// The room around the title that the highlight fills.
    static let inset = CGSize(width: 4, height: 2)

    func makeBody(configuration: Configuration) -> some View {
        Crumb(configuration: configuration)
    }

    private struct Crumb: View {
        let configuration: Configuration
        @State private var isHovered = false

        var body: some View {
            configuration.label
                .padding(.horizontal, CrumbStyle.inset.width)
                .padding(.vertical, CrumbStyle.inset.height)
                .background(
                    Color.primary.opacity(configuration.isPressed ? 0.1 : isHovered ? 0.06 : 0),
                    in: RoundedRectangle(cornerRadius: 5, style: .continuous)
                )
                .contentShape(Rectangle())
                .onHover { isHovered = $0 }
        }
    }
}

/// The calendar-page symbol that shows the day of the month, as "28.calendar".
enum TodaySymbol {
    static func name(for date: Date = .now) -> String {
        "\(Calendar.current.component(.day, from: date)).calendar"
    }
}
