import AppKit
import Foundation
import Observation
import OutlineCore

/// Where the caret is: which row, and the UTF-16 offset inside its text or note.
struct EditorFocus: Equatable {
    var id: UUID
    var caret: Int
    var inNote = false
}

/// The outline file could not be read at launch.
struct LoadProblem: Equatable {
    /// Where the unreadable file was moved. Nil if it could not be moved, in
    /// which case it is left in place and nothing is saved.
    var backupURL: URL?
}

/// Says that rows went somewhere out of sight, with a way to take it back.
struct MoveNotice: Equatable {
    let id = UUID()
    var text: String
}

/// How a change is recorded for undo.
enum UndoGrouping {
    /// One undo step, recorded only if the outline changed.
    case structural
    /// Typing in one row. A run of edits to the same row is one undo step.
    case typing(UUID)
    /// Not undoable.
    case none
}

/// Owns the outline for the window, its undo history, and saves it to disk.
///
/// The JSON file on this Mac is the outline. Sync brings other devices' changes
/// into it, and nothing here waits for the network.
@MainActor
@Observable
final class OutlineStore {
    private(set) var outline: Outline
    var zoomRootID: UUID? {
        didSet {
            // Remembered for a launch that opens where the last one left off.
            if !CloudSetup.isTestRun {
                UserDefaults.standard.set(zoomRootID?.uuidString, forKey: AppSettings.lastZoomKey)
            }
        }
    }

    /// Whether the outline is filtered, and by what.
    private(set) var isSearching = false
    private(set) var searchQuery = ""

    /// Whether the command palette is showing, and what is typed in it.
    private(set) var isPaletteOpen = false
    var paletteQuery = ""
    /// The rows the palette is choosing a new parent for. Empty while it is
    /// the ordinary palette.
    private(set) var movingIDs: [UUID] = []
    /// Goes up each time the palette opens, so it starts afresh.
    private(set) var paletteOpenings = 0
    /// Shown after "Move to…" until the outline changes again.
    private(set) var moveNotice: MoveNotice?
    /// Where the caret was when the palette opened.
    @ObservationIgnored private var focusBeforePalette: EditorFocus?

    /// Whether the window shows the Today list in place of the outline.
    private(set) var isShowingToday = false
    /// Goes up when the calendar day changes, so views that show dates redraw.
    private(set) var dayChanges = 0
    /// Called when the calendar day changes. Set by the editor.
    @ObservationIgnored var onDayChanged: (() -> Void)?

    /// Set when the outline file was there at launch but could not be read.
    private(set) var loadProblem: LoadProblem?
    /// Why the last save failed. Cleared by the next save that works.
    private(set) var saveError: String?
    /// Why the last backup failed. The outline itself may still be saved.
    private(set) var backupError: String?
    /// Whether the window to restore a backup is showing.
    var isChoosingBackup = false
    @ObservationIgnored private var ignoresBackupErrors = false
    /// The dated copies of the outline file.
    @ObservationIgnored let backups: OutlineBackups
    /// True when the unreadable file is still in place, so saving would
    /// replace it.
    private(set) var isSavingBlocked = false

    /// Goes up each time the outline changes, undo and redo included. Caches
    /// of things worked out from the outline are good for one version.
    @ObservationIgnored private(set) var version = 0
    @ObservationIgnored private var tagCache: [UUID?: [(name: String, count: Int)]] = [:]
    /// The last match count worked out, and what it was worked out for.
    @ObservationIgnored private var knownMatchCount: (version: Int, root: UUID?, search: OutlineSearch, count: Int)?
    /// What the server is known to have, or `nil` while sync has never run.
    /// It is always saved together with the outline.
    @ObservationIgnored private(set) var syncState: OutlineSyncState?
    /// Goes up each time `syncState` changes, so a save can leave it out.
    @ObservationIgnored private var syncVersion = 0
    /// What came from other devices since the oldest undo step.
    @ObservationIgnored private var remoteHistory = RemoteHistory()
    @ObservationIgnored private let writer: OutlineFileWriter
    /// The newest version whose save has reported back.
    @ObservationIgnored private var reportedSaveVersion = 0

    /// The one undo history for the outline. Text views do not keep their own.
    @ObservationIgnored let undoManager = UndoManager()
    /// Asked for the caret position when a change is recorded.
    @ObservationIgnored var focusProvider: (() -> EditorFocus?)?
    /// Called after undo or redo replaced the outline, with the caret to restore.
    @ObservationIgnored var onRestore: ((EditorFocus?) -> Void)?

    /// Called after changes from another device came in. Set by the editor.
    @ObservationIgnored var onRemoteChange: ((EditorFocus?) -> Void)?
    /// Called each time the outline has been saved. Set by the sync.
    @ObservationIgnored var onSaved: (() -> Void)?
    /// When text was last typed.
    @ObservationIgnored private var lastTyped = ContinuousClock.now - .seconds(60)

    /// Runs a command on the row that has the caret. Set by the editor.
    @ObservationIgnored var commandHandler: ((RowCommand) -> Void)?

    /// Puts the caret back in the outline, where it was if that is known.
    /// Set by the editor.
    @ObservationIgnored var restoreFocus: ((EditorFocus?) -> Void)?
    /// Called before a filter is set, so the editor puts the caret in the
    /// first match once the rows are filtered.
    @ObservationIgnored var onFilterApplied: ((String) -> Void)?
    /// Called before the window moves to a row, with the row and the bullet
    /// the window will be zoomed into.
    @ObservationIgnored var onJump: ((UUID, UUID?) -> Void)?
    /// Moves rows under another parent, or to the top level for `nil`, and
    /// returns whether they moved. Set by the editor.
    @ObservationIgnored var moveHandler: (([UUID], UUID?) -> Bool)?
    /// Called as the filter is cleared, before the query is emptied.
    @ObservationIgnored var onSearchEnded: (() -> Void)?

    /// Puts the caret in the note under the title of the zoomed page, and says
    /// where it is while it is there. Set by the note.
    @ObservationIgnored var focusPageNote: ((Int) -> Void)?
    @ObservationIgnored var pageNoteCaret: (() -> Int?)?
    /// Puts the caret in the first row. Set by the editor.
    @ObservationIgnored var leavePageNote: (() -> Void)?

    /// The row the editor puts the caret in when it opens, instead of the first.
    @ObservationIgnored private(set) var firstFocus: UUID?

    @ObservationIgnored private var typingRunID: UUID?
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private let fileURL: URL

    init() {
        // Keep the original storage directory so existing outlines and backups stay accessible.
        let url = URL.applicationSupportDirectory
            .appending(path: CloudSetup.testFolder ?? "Kerja", directoryHint: .isDirectory)
            .appending(path: "outline.json")
        fileURL = url
        backups = OutlineBackups(
            folder: url.deletingLastPathComponent().appending(path: "Backups", directoryHint: .isDirectory)
        )
        var storage = OutlineStorage(outlineURL: url, server: CloudSetup.isProduction ? nil : "development")

        guard FileManager.default.fileExists(atPath: url.path) else {
            writer = OutlineFileWriter(storage: storage, backups: backups)
            // First launch.
            let first = Outline.firstLaunch()
            outline = first.outline
            Self.rememberGuide(first.guide)
            firstFocus = first.empty
            return
        }
        do {
            let saved = try storage.load()
            outline = saved.outline
            syncState = saved.sync
            writer = OutlineFileWriter(storage: storage, backups: backups)
            // What is on disk is this outline, so quitting unchanged writes nothing.
            writer.noteWritten(version: 0)
        } catch {
            NSLog("Aras could not read the outline: \(error)")
            // Without its outline the sync state is worse than none: it would
            // read as if everything had been deleted. `storage` drops it.
            writer = OutlineFileWriter(storage: storage, backups: backups)
            let first = Outline.firstLaunch()
            outline = first.outline
            Self.rememberGuide(first.guide)
            firstFocus = first.empty
            // The file may still hold the user's outline. Move it out of the
            // way so the next save cannot replace it.
            let backup = url.deletingLastPathComponent()
                .appending(path: "outline-unreadable-\(Self.timestamp()).json")
            do {
                try FileManager.default.moveItem(at: url, to: backup)
                loadProblem = LoadProblem(backupURL: backup)
            } catch {
                NSLog("Aras could not set the unreadable outline aside: \(error)")
                isSavingBlocked = true
                loadProblem = LoadProblem(backupURL: nil)
            }
        }
    }

    private static func timestamp() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return formatter.string(from: .now)
    }

    /// Starts where Settings says to. A first launch, or one that could not
    /// read the outline, starts at the top.
    func openLaunchPlace() {
        guard !CloudSetup.isTestRun, firstFocus == nil else { return }
        switch AppSettings.shared.launchPlace {
        case .top:
            break
        case .lastPlace:
            let last = UserDefaults.standard.string(forKey: AppSettings.lastZoomKey).flatMap(UUID.init)
            if let last, outline[last] != nil {
                zoomRootID = last
            }
        case .today:
            isShowingToday = true
        }
    }

    /// Puts the number of tasks due today or overdue on the Dock icon, if Settings asks for it.
    func updateDockBadge() {
        guard AppSettings.shared.showsDockBadge else {
            NSApp?.dockTile.badgeLabel = nil
            return
        }
        let count = outline.dueTasks().all.count
        NSApp?.dockTile.badgeLabel = count == 0 ? nil : "\(count)"
    }

    func dismissLoadProblem() {
        // While saving is blocked the warning is the only sign of it.
        guard !isSavingBlocked else { return }
        loadProblem = nil
    }

    func dismissBackupError() {
        backupError = nil
        // It would come back with every save.
        ignoresBackupErrors = true
    }

    // MARK: Backups

    /// Opens the window that lists the backups. What is typed so far is saved first.
    func chooseBackup() {
        closePalette()
        saveNow()
        isChoosingBackup = true
    }

    /// Puts a backup in place of the outline. It is one undo step, and the
    /// outline it replaces is backed up first.
    func restore(_ restored: Outline) {
        endSearch()
        saveNow()
        writer.backUpBeforeNextWrite()
        update { outline in
            let old = outline
            outline.replace(with: restored)
            outline.markChanges(since: old)
        }
        if let root = zoomRootID, outline[root] == nil {
            zoomRootID = nil
        }
        onRestore?(nil)
    }

    /// The folder that holds the outline file and any file set aside.
    var storageFolderURL: URL {
        fileURL.deletingLastPathComponent()
    }

    /// Every change to the outline goes through here so it is saved and undoable.
    @discardableResult
    func update<T>(undo grouping: UndoGrouping = .structural, _ change: (inout Outline) -> T) -> T {
        let result: T
        let revision = outline.revision
        var tagsMayHaveChanged = true
        switch grouping {
        case .none:
            result = change(&outline)

        case .typing(let id):
            lastTyped = .now
            if typingRunID != id {
                registerUndo(restoring: snapshot())
                typingRunID = id
            }
            let hadTag = mayHaveTag(id)
            result = change(&outline)
            tagsMayHaveChanged = hadTag || mayHaveTag(id)

        case .structural:
            typingRunID = nil
            let before = snapshot()
            result = change(&outline)
            if outline.revision != revision {
                registerUndo(restoring: before)
            }
        }
        if outline.revision != revision {
            version += 1
            if tagsMayHaveChanged {
                tagCache = [:]
            }
            moveNotice = nil
            scheduleSave()
        }
        return result
    }

    private func mayHaveTag(_ id: UUID) -> Bool {
        guard let node = outline[id] else { return true }
        return node.text.contains("#") || node.note.contains("#")
    }

    /// How many rows under `root` match a search. The editor runs the same
    /// search to list the rows and passes its count on, so asking here is
    /// usually free.
    func matchCount(root: UUID?, matching search: OutlineSearch) -> Int {
        // Read the outline even when the answer is known, so the view that
        // shows the count is redrawn when the outline changes.
        let outline = outline
        if let known = knownMatchCount, known.version == version, known.root == root, known.search == search {
            return known.count
        }
        let count = outline.matchCount(root: root, matching: search)
        knownMatchCount = (version, root, search, count)
        return count
    }

    func noteMatchCount(_ count: Int, root: UUID?, matching search: OutlineSearch) {
        knownMatchCount = (version, root, search, count)
    }

    /// Every tag used under `root` with the number of rows that carry it,
    /// most used first. Worked out once for each change to the outline's tags.
    func tagCounts(root: UUID?) -> [(name: String, count: Int)] {
        // Read the outline even when the answer is known, so a view that
        // shows the tags is redrawn when the outline changes.
        let outline = outline
        if let known = tagCache[root] { return known }
        let counts = outline.tagCounts(root: root)
        tagCache[root] = counts
        return counts
    }

    /// Sends a menu command to the row that has the caret.
    func perform(_ command: RowCommand) {
        // The palette has the keyboard, so there is no row to act on. The
        // menu takes Command-Return before the palette sees it, and there it
        // means "filter by what is typed".
        guard !isPaletteOpen else {
            if command == .moveTo, movingIDs.isEmpty {
                closePalette()
                commandHandler?(command)
            } else if command == .toggleCompleted, movingIDs.isEmpty {
                applyFilter(paletteQuery)
            }
            return
        }
        commandHandler?(command)
    }

    /// Switches between the outline and the list of tasks due today or overdue.
    func toggleToday() {
        closePalette(restoringFocus: false)
        if isShowingToday {
            isShowingToday = false
        } else {
            // Today lists the whole outline, so a search does not carry over.
            endSearch()
            isShowingToday = true
        }
    }

    /// At midnight, or on waking after it, due dates read differently and
    /// other tasks are due.
    func dayChanged() {
        dayChanges += 1
        onDayChanged?()
        updateDockBadge()
    }

    /// Leaves Today for the outline, zoomed into `root`.
    func showOutline(zoomedTo root: UUID?) {
        zoomRootID = root
        isShowingToday = false
    }

    /// Opens the command palette, or closes it if it is open. It starts with
    /// the filter in it, if there is one, ready to be changed.
    func togglePalette() {
        if isPaletteOpen {
            closePalette()
            return
        }
        focusBeforePalette = focusProvider?()
        paletteQuery = searchQuery
        paletteOpenings += 1
        isPaletteOpen = true
    }

    // MARK: Move to…

    /// Opens the palette to choose where `ids` go.
    func chooseDestination(for ids: [UUID]) {
        guard !ids.isEmpty, !isPaletteOpen else { return }
        focusBeforePalette = focusProvider?()
        paletteQuery = ""
        movingIDs = ids
        paletteOpenings += 1
        isPaletteOpen = true
    }

    /// Sends the rows the palette was opened for to the end of `parent`, or of
    /// the top level for `nil`. `title` is what the notice calls it.
    func moveChosenRows(to parent: UUID?, title: String) {
        let ids = movingIDs
        guard outline.canMove(ids, under: parent) else { return }
        closePalette(restoringFocus: false)
        guard moveHandler?(ids, parent) == true else { return }
        if let parent {
            let recent = [parent.uuidString] + recentDestinationIDs.filter { $0 != parent.uuidString }
            UserDefaults.standard.set(Array(recent.prefix(20)), forKey: Self.recentDestinationsKey)
        }
        moveNotice = MoveNotice(text: "Moved \(ids.count == 1 ? "1 row" : "\(ids.count) rows") to \(title)")
    }

    /// The rows being dragged by their bullets, for a drop outside the outline.
    var draggedIDs: [UUID] = []

    /// Sends the dragged rows to the end of `parent`, as a drop on its crumb does.
    func moveDraggedRows(to parent: UUID?, title: String) -> Bool {
        let ids = draggedIDs
        guard !ids.isEmpty, outline.canMove(ids, under: parent), moveHandler?(ids, parent) == true else { return false }
        moveNotice = MoveNotice(text: "Moved \(ids.count == 1 ? "1 row" : "\(ids.count) rows") to \(title)")
        return true
    }

    func dismissMoveNotice() {
        moveNotice = nil
    }

    private static let recentDestinationsKey = "RecentMoveDestinations"

    private var recentDestinationIDs: [String] {
        UserDefaults.standard.stringArray(forKey: Self.recentDestinationsKey) ?? []
    }

    /// Where rows were last moved to, newest first, leaving out what cannot
    /// take the rows being moved.
    var recentDestinations: [UUID] {
        let usable = recentDestinationIDs.compactMap(UUID.init).filter { outline.canMove(movingIDs, under: $0) }
        return Array(usable.prefix(5))
    }

    /// Closes the palette. The caret goes back where it was unless the caller
    /// is about to put it somewhere else.
    func closePalette(restoringFocus: Bool = true) {
        guard isPaletteOpen else { return }
        isPaletteOpen = false
        movingIDs = []
        let focus = focusBeforePalette
        focusBeforePalette = nil
        if restoringFocus {
            restoreFocus?(focus)
        }
    }

    /// Filters the outline by `query` and puts the caret in the first match.
    /// An empty query clears the filter.
    func applyFilter(_ query: String) {
        let query = query.trimmingCharacters(in: .whitespaces)
        guard !OutlineSearch(query).isEmpty else {
            closePalette(restoringFocus: !isSearching)
            endSearch()
            return
        }
        closePalette(restoringFocus: false)
        onFilterApplied?(query)
        isShowingToday = false
        searchQuery = query
        isSearching = true
    }

    /// Shows a row and puts the caret in it. The window stays where it is if
    /// the row is in view there, and otherwise zooms into the row's parent.
    func jump(to id: UUID) {
        guard let node = outline[id] else { return }
        closePalette(restoringFocus: false)
        var root = node.parentID
        if !isShowingToday {
            let chain = outline.ancestors(of: id)
            var inside: ArraySlice<OutlineNode>? = chain[...]
            if let zoomRootID {
                inside = chain.firstIndex { $0.id == zoomRootID }.map { chain[($0 + 1)...] }
            }
            if let inside, inside.allSatisfy({ !$0.isCollapsed }) {
                root = zoomRootID
            }
        }
        show(id, zoomedTo: root)
    }

    /// Leaves any filter or Today, zooms into `root` and puts the caret in `id`.
    func show(_ id: UUID, zoomedTo root: UUID?) {
        closePalette(restoringFocus: false)
        onJump?(id, root)
        searchQuery = ""
        isSearching = false
        isShowingToday = false
        zoomRootID = root
    }

    /// Filters the outline by a tag. Asking for the tag that is already the
    /// whole search closes the search instead.
    func toggleTagSearch(_ name: String) {
        let current = searchQuery.trimmingCharacters(in: .whitespaces)
        if isSearching, current.hasPrefix("#"), OutlineTags.key(String(current.dropFirst())) == OutlineTags.key(name) {
            endSearch()
        } else {
            isShowingToday = false
            searchQuery = "#" + name
            isSearching = true
        }
    }

    /// Clears the filter, shows the whole outline and returns to the editor.
    func endSearch() {
        guard isSearching else { return }
        onSearchEnded?()
        searchQuery = ""
        isSearching = false
    }

    /// Ends the current run of typing, so the next edit starts a new undo step.
    func breakTypingRun() {
        typingRunID = nil
    }

    private struct Snapshot {
        var outline: Outline
        var focus: EditorFocus?
        /// How much of `remoteHistory` is in the outline already.
        var remoteMark: Int
    }

    private func snapshot() -> Snapshot {
        Snapshot(outline: outline, focus: focusProvider?(), remoteMark: remoteHistory.mark)
    }

    private func registerUndo(restoring snapshot: Snapshot) {
        undoManager.registerUndo(withTarget: self) { store in
            MainActor.assumeIsolated {
                // Registering during undo records the redo step, and the reverse.
                store.registerUndo(restoring: store.snapshot())
                // The copy is older than what other devices have sent since.
                let current = store.outline
                var restored = store.remoteHistory.updated(snapshot.outline, from: snapshot.remoteMark, current: current)
                restored.markChanges(since: current)
                store.outline = restored
                store.typingRunID = nil
                store.version += 1
                store.tagCache = [:]
                store.moveNotice = nil
                if let root = store.zoomRootID, store.outline[root] == nil {
                    store.zoomRootID = nil
                }
                store.scheduleSave()
                store.onRestore?(snapshot.focus)
            }
        }
    }

    // MARK: Sync

    /// What the server has yet to hear about. Works on copies, off the main
    /// thread, since it looks at every node.
    func pendingChanges() async -> [SyncRecord] {
        let outline = outline
        let state = syncState ?? OutlineSyncState()
        return await Task.detached(priority: .utility) { state.pendingChanges(in: outline) }.value
    }

    /// Notes that the server has taken these records as they are.
    func didUpload(_ records: [SyncRecord]) {
        guard !records.isEmpty else { return }
        var state = syncState ?? OutlineSyncState()
        syncState = nil
        state.didSave(records)
        syncState = state
        syncVersion += 1
        version += 1
        scheduleSave()
    }

    /// Starts over with an account, knowing nothing of what it holds. The
    /// outline stays, and is backed up before anything is merged into it.
    func beginSync(account: String) {
        saveNow()
        writer.backUpBeforeNextWrite()
        syncState = OutlineSyncState(account: account)
        syncVersion += 1
        version += 1
        scheduleSave()
    }

    /// Forgets the server. Syncing again later starts from the beginning.
    func endSync() {
        syncState = OutlineSyncState()
        syncVersion += 1
        version += 1
        scheduleSave()
    }

    /// Notes how far the server has been read. It is saved with the next
    /// change, and if it never is, the same changes are only read again.
    func noteSyncPosition(_ position: Data) {
        syncState?.position = position
    }

    /// Whether changes from elsewhere should wait, so the row being typed in
    /// or dragged does not change under the user's hands.
    var isBusy: Bool {
        ContinuousClock.now - lastTyped < .milliseconds(1500)
            || NSEvent.pressedMouseButtons != 0
            || (NSApp.keyWindow?.firstResponder as? NSTextView)?.hasMarkedText() == true
    }

    /// Takes the starter guide away, to make room for the user's own outline.
    func removeUntouchedGuide() {
        let isUntouched = isUntouched
        let guides = untouchedGuides
        guard isUntouched || !guides.isEmpty else { return }
        // Nothing in it is the user's, and undoing back to it would only
        // add it to the outline that is about to arrive.
        undoManager.removeAllActions()
        typingRunID = nil
        if isUntouched {
            outline.replace(with: Outline())
        } else {
            for guide in guides { outline.delete(guide) }
        }
    }

    /// Brings changes from other devices into the outline. It is not an undo
    /// step, and undoing an earlier edit keeps what came in here.
    func receive(_ records: [SyncRecord]) async {
        guard !records.isEmpty else { return }
        if records.count > 1_000 {
            // A first download can take longer than a frame, so it is merged
            // into a copy. That only counts if nothing was edited meanwhile.
            for _ in 0..<3 {
                let version = version
                let start = (outline: outline, state: syncState ?? OutlineSyncState())
                let merged = await Task.detached(priority: .userInitiated) {
                    var (outline, state) = start
                    let result = state.merge(records, into: &outline)
                    return (outline, state, result)
                }.value
                // Cancelled when the account changed, and these are from the old one.
                guard !Task.isCancelled else { return }
                guard version == self.version else { continue }
                let focus = focusProvider?()
                outline = merged.0
                syncState = merged.1
                didReceive(merged.2, focus: focus)
                return
            }
        }
        let focus = focusProvider?()
        var state = syncState ?? OutlineSyncState()
        // Only one copy may be left, or changing it would first copy it all.
        syncState = nil
        let result = state.merge(records, into: &outline)
        syncState = state
        didReceive(result, focus: focus)
    }

    private func didReceive(_ result: OutlineMergeResult, focus: EditorFocus?) {
        syncVersion += 1
        version += 1
        scheduleSave()
        guard !result.isEmpty else { return }

        if undoManager.canUndo || undoManager.canRedo {
            remoteHistory.record(result)
        } else {
            remoteHistory.removeAll()
        }
        tagCache = [:]
        moveNotice = nil
        if let root = zoomRootID, outline[root] == nil {
            zoomRootID = nil
        }
        onRemoteChange?(focus)
    }

    /// Saves before returning. For quitting, and for trying again after a
    /// failure. Edits are saved by `scheduleSave`, off the main thread.
    func saveNow() {
        saveTask?.cancel()
        guard !isSavingBlocked else { return }
        let outline = outline
        let version = version
        finishSave(of: version, Result { try writer.write(outline, sync: syncState, syncVersion: syncVersion, version: version) })
    }

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled, let self else { return }
            self.updateDockBadge()
            guard !self.isSavingBlocked else { return }
            // The outline is a value, so the copy handed over is the outline
            // as it is now, whatever is typed while it is written.
            let outline = self.outline
            let sync = self.syncState
            let syncVersion = self.syncVersion
            let version = self.version
            let writer = self.writer
            let result = await Task.detached(priority: .utility) {
                Result { try writer.write(outline, sync: sync, syncVersion: syncVersion, version: version) }
            }.value
            self.finishSave(of: version, result)
        }
    }

    private func finishSave(of version: Int, _ result: Result<(any Error)?, any Error>) {
        // A slow save of an older outline says nothing about the newest one.
        guard version >= reportedSaveVersion else { return }
        reportedSaveVersion = version
        switch result {
        case .success(let backupFailure):
            onSaved?()
            if saveError != nil {
                saveError = nil
            }
            if let backupFailure {
                NSLog("Aras could not back up the outline: \(backupFailure)")
                if !ignoresBackupErrors {
                    backupError = backupFailure.localizedDescription
                }
            } else if backupError != nil {
                backupError = nil
            }
        case .failure(let error):
            NSLog("Aras could not save the outline: \(error)")
            saveError = error.localizedDescription
        }
    }
}

/// Writes the outline file. Saves can come from the main thread and from the
/// background, so they take turns, and an older outline never replaces a
/// newer one on disk. The file is backed up before the first save after
/// launch replaces it, and once an hour from then on.
private final class OutlineFileWriter: @unchecked Sendable {
    private var storage: OutlineStorage
    private let lock = NSLock()
    private var writtenVersion: Int?
    /// The sync state on disk. At launch it is the one that was read.
    private var writtenSyncVersion = 0
    private let backups: OutlineBackups
    private var mustBackUp = true

    init(storage: OutlineStorage, backups: OutlineBackups) {
        self.storage = storage
        self.backups = backups
    }

    func noteWritten(version: Int) {
        lock.lock()
        defer { lock.unlock() }
        writtenVersion = max(writtenVersion ?? version, version)
    }

    func backUpBeforeNextWrite() {
        lock.lock()
        defer { lock.unlock() }
        mustBackUp = true
    }

    /// Returns why the backup failed, if it did. The outline is saved all the
    /// same, since losing new work is worse than missing a backup.
    func write(
        _ outline: Outline,
        sync: OutlineSyncState?,
        syncVersion: Int,
        version: Int
    ) throws -> (any Error)? {
        lock.lock()
        defer { lock.unlock() }
        if let writtenVersion, writtenVersion >= version { return nil }
        let url = storage.outlineURL
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        var backupFailure: (any Error)?
        do {
            let days = UserDefaults.standard.object(forKey: AppSettings.backupRetentionKey) as? Int
            try backups.backUp(url, always: mustBackUp, keepingDays: days ?? OutlineBackups.longestKept)
            mustBackUp = false
        } catch {
            backupFailure = error
        }
        try storage.save(outline, sync: syncVersion == writtenSyncVersion ? nil : sync)
        writtenSyncVersion = syncVersion
        writtenVersion = version
        return backupFailure
    }
}
