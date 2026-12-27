import OutlineCore
import SwiftUI

struct ContentView: View {
    let store: OutlineStore

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if hasBanner || hasHeader {
                // Keeps a banner, the filter or a page header clear of the toolbar items.
                Color.clear.frame(height: Self.titleBarHeight)
            }
            StorageWarnings(store: store)
            if store.isSearching {
                FilterPill(store: store)
            }
            if store.isShowingToday {
                TodayHeader(store: store)
            } else {
                ZoomHeader(store: store)
            }
            OutlineEditor(
                store: store,
                rootID: store.zoomRootID,
                query: store.searchQuery,
                showsToday: store.isShowingToday,
                // With nothing above them, the rows start where a page header would.
                topInset: hasBanner || hasHeader ? 8 : Self.titleBarHeight + PageHeader.top
            )
            .overlay(alignment: .bottom) {
                if let notice = store.moveNotice {
                    MoveNoticeView(store: store, notice: notice)
                }
            }
        }
        // The window has no bar: the outline runs to its top edge, and the
        // traffic lights and the Today button float over it.
        .ignoresSafeArea(.container, edges: .top)
        .toolbar(removing: .title)
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        .toolbar {
            ToolbarSpacer(.flexible)
            ToolbarItem(placement: .primaryAction) {
                Toggle(isOn: Binding(get: { store.isShowingToday }, set: { _ in store.toggleToday() })) {
                    Label("Today", systemImage: "calendar")
                }
                .help("Tasks due today or overdue (⌘T)")
            }
            // A bare icon, with no glass behind it.
            .sharedBackgroundVisibility(.hidden)
        }
        .frame(minWidth: 480, minHeight: 360)
        .background(Color(nsColor: .textBackgroundColor))
        .overlay {
            if store.isPaletteOpen {
                ZStack(alignment: .top) {
                    // Dims the outline a little and closes the palette on a click outside it.
                    Color.black.opacity(0.06)
                        .contentShape(Rectangle())
                        .onTapGesture { store.closePalette() }
                    CommandPalette(store: store)
                        .id(store.paletteOpenings)
                        .padding(.top, 44)
                        .padding(.horizontal, 24)
                        .padding(.bottom, 24)
                }
            }
        }
        .sheet(isPresented: Bindable(store).isChoosingBackup) {
            BackupChooser(store: store)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
            store.saveNow()
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged).receive(on: RunLoop.main)) { _ in
            store.dayChanged()
        }
    }

    /// The strip at the top of the window that the traffic lights and the Today button sit in.
    private static let titleBarHeight: CGFloat = 28

    private var hasHeader: Bool { store.isShowingToday || store.zoomRootID != nil }
    private var hasBanner: Bool {
        store.isSearching || store.loadProblem != nil || store.backupError != nil || store.saveError != nil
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
            Button("Undo") { store.undoManager.undo() }
                .controlSize(.small)
        }
        .font(.system(size: 13))
        .padding(.leading, 14)
        .padding(.trailing, 8)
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
                banner("Aras could not read your outline, so it started a new one. The old file was kept as \(backup.lastPathComponent).") {
                    Button("Restore from Backup…") { store.chooseBackup() }
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([backup]) }
                    Button("Dismiss") { store.dismissLoadProblem() }
                }
            } else {
                banner("Aras could not read your outline. Changes will not be saved, so the existing file is not replaced.") {
                    Button("Show in Finder") { NSWorkspace.shared.open(store.storageFolderURL) }
                }
            }
        }
        if let error = store.backupError {
            banner("Your outline is saved, but Aras could not make a backup of it. \(error)") {
                Button("Dismiss") { store.dismissBackupError() }
            }
        }
        if let error = store.saveError {
            banner("Aras could not save your outline. \(error)") {
                Button("Try Again") { store.saveNow() }
            }
        }
    }

    private func banner(_ message: String, @ViewBuilder actions: () -> some View) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.yellow)
            Text(message)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            actions()
                .controlSize(.small)
        }
        .font(.system(size: 12))
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(.yellow.opacity(0.15))
    }
}

/// What the outline is filtered by, with the number of matches. Clicking it
/// opens the palette to change the filter, and the cross clears it.
private struct FilterPill: View {
    let store: OutlineStore

    var body: some View {
        HStack(spacing: 6) {
            Button {
                store.togglePalette()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "line.3.horizontal.decrease")
                        .foregroundStyle(.secondary)
                    Text(store.searchQuery)
                        .lineLimit(1)
                    Text(matchSummary)
                        .font(.system(size: 12).monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Change the filter (⌘F)")

            Button {
                store.endSearch()
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help("Clear the filter (esc)")
            .accessibilityLabel("Clear filter")
        }
        .font(.system(size: 12))
        .padding(.leading, 10)
        .padding(.trailing, 6)
        .padding(.vertical, 4)
        .background(.quaternary.opacity(0.5), in: Capsule())
        // Lines up with the bullets of the rows below.
        .padding(.horizontal, 31)
        .padding(.top, 10)
        .frame(maxWidth: RowStyle.columnWidth, alignment: .leading)
        .frame(maxWidth: .infinity)
    }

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
            .buttonStyle(.plain)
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

    var body: some View {
        if let rootID = store.zoomRootID, let root = store.outline[rootID] {
            VStack(alignment: .leading, spacing: PageHeader.gap) {
                HStack(spacing: 4) {
                    crumb("Home", target: nil)
                    ForEach(store.outline.ancestors(of: rootID)) { ancestor in
                        Image(systemName: "chevron.right").font(.system(size: 8, weight: .semibold))
                        crumb(title(of: ancestor), target: ancestor.id)
                    }
                }
                .font(.system(size: 12))
                .foregroundStyle(PageHeader.secondary)

                Text(title(of: root))
                    .font(PageHeader.titleFont)
                    .tracking(PageHeader.titleTracking)
                    .lineLimit(2)

                PageNote(store: store, id: rootID, note: root.note)
            }
            // Lines up with the bullets of the top-level rows below.
            .padding(.horizontal, 35)
            .padding(.top, PageHeader.top)
            .padding(.bottom, PageHeader.bottom)
            .frame(maxWidth: RowStyle.columnWidth, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
    }

    private func crumb(_ title: String, target: UUID?) -> some View {
        Button(title) { store.zoomRootID = target }
            .buttonStyle(.plain)
            .lineLimit(1)
    }

    private func title(of node: OutlineNode) -> String {
        node.text.isEmpty ? "Untitled" : node.text
    }
}
