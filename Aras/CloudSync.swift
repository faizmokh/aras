import AppKit
import CloudKit
import Observation
import os
import OutlineCore

/// Keeps the outline in step with the user's iCloud account.
///
/// `CKSyncEngine` sends changes and fetches those it gets a push about. This
/// decides what to say: it sends what `OutlineStore.pendingChanges` finds, and
/// hands the store what comes in. The outline on this Mac works the same
/// whatever happens here.
///
/// Pushes can be missed, and without one the engine does not ask the server,
/// not even when told to fetch. So this also looks for itself now and then.
/// A change may arrive both ways. Whichever version is newest counts.
@MainActor
@Observable
final class CloudSync {
    enum Status: Equatable {
        case off
        /// The build is not signed for iCloud.
        case unavailable
        case connecting
        case signedOut
        /// The Mac is signed in to another account than the one last synced with.
        case otherAccount
        /// The outline was deleted from iCloud, so sync was turned off.
        case removed
        case syncing
        /// Changes are still to be sent.
        case waiting(Int)
        case upToDate
        /// Something the user has to deal with, or that will be tried again.
        case problem(String)
    }

    private enum Phase { case off, connecting, signedOut, otherAccount, removed, running }

    private static let enabledKey = "SyncWithICloud"
    private nonisolated static let log = Logger(subsystem: "com.faizmokh.aras", category: "sync")

    private let store: OutlineStore
    private var phase = Phase.off
    private var isFetching = false
    private var isSending = false
    private var problem: String?
    private var outboxCount = 0
    /// When this Mac and the server last had the same outline.
    private(set) var lastSynced: Date?

    @ObservationIgnored private var container: CKContainer?
    @ObservationIgnored private var engine: CKSyncEngine?
    @ObservationIgnored private var startTask: Task<Void, Never>?
    @ObservationIgnored private var accountObserver: Task<Void, Never>?

    /// Records from the server that are not in the outline yet, oldest first.
    @ObservationIgnored private var inbox: [Incoming] = []
    /// How far the server has been read, by the engine and by `catchUp`.
    private struct Position: Codable {
        var engine: Data?
        var zone: Data?
    }

    /// What is saved, and what will be once the inbox is merged.
    @ObservationIgnored private var position = Position()
    @ObservationIgnored private var heldPosition: Position?
    /// When the server got the version of each node that was last merged here.
    @ObservationIgnored private var merged: [UUID: Date] = [:]
    @ObservationIgnored private var catchUpTask: Task<Bool, Never>?
    @ObservationIgnored private var lastCatchUp = Date.distantPast
    @ObservationIgnored private var checkTasks: [Task<Void, Never>] = []
    private var isCatchingUp = false
    /// From when changes arrive until they are in the outline.
    private var isMerging = false
    @ObservationIgnored private var flushTask: Task<Void, Never>?
    /// What to send, parents first.
    @ObservationIgnored private var outbox: [SyncRecord] = [] {
        didSet { if outboxCount != outbox.count { outboxCount = outbox.count } }
    }
    @ObservationIgnored private var refreshTask: Task<Void, Never>?
    /// Goes up when what the server is known to have changes. An outbox
    /// worked out before that could undo what just came in.
    @ObservationIgnored private var generation = 0
    /// What the engine has been given since it last began to send.
    @ObservationIgnored private var attempted: Set<UUID> = []
    /// Nodes that were refused, whose server version is needed to send them again.
    @ObservationIgnored private var refused: Set<UUID> = []
    /// Changes the server will not take, however often they are sent.
    @ObservationIgnored private var rejected: [UUID: SyncRecord] = [:]
    /// The server's version of nodes sent lately. Without it a change is still
    /// safe, only slower: the server refuses it once and sends its version.
    @ObservationIgnored private var known: [UUID: CKRecord] = [:]
    @ObservationIgnored private var sendTask: Task<Void, Never>?
    @ObservationIgnored private var batchesGiven = 0
    /// Nothing is sent until what is on the server has been seen once.
    @ObservationIgnored private var maySend = false
    @ObservationIgnored private var retryDelay: TimeInterval = 0
    @ObservationIgnored private var retryAt = Date.distantPast
    @ObservationIgnored private var retryTask: Task<Void, Never>?

    struct Incoming: Sendable {
        var change: SyncRecord
        var record: CKRecord
    }

    init(store: OutlineStore) {
        self.store = store
        guard CloudSetup.isAvailable else { return }
        store.onSaved = { [weak self] in self?.refreshOutbox() }
        accountObserver = Task { [weak self] in
            for await _ in NotificationCenter.default.notifications(named: .CKAccountChanged).map({ _ in () }) {
                // A running engine reports this itself.
                guard let self, self.engine == nil, self.isEnabled else { continue }
                self.connect()
            }
        }
        checkTasks = [
            Task { [weak self] in
                let activations = NotificationCenter.default
                    .notifications(named: NSApplication.didBecomeActiveNotification).map { _ in () }
                for await _ in activations {
                    guard let self else { return }
                    if self.lastCatchUp.timeIntervalSinceNow < -30 { self.catchUp() }
                }
            },
            Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(600))
                    self?.catchUp()
                }
            },
        ]
        if isEnabled { connect() }
    }

    // MARK: For the interface

    var status: Status {
        guard CloudSetup.isAvailable else { return .unavailable }
        switch phase {
        case .off: return .off
        case .connecting: return problem.map(Status.problem) ?? .connecting
        case .signedOut: return .signedOut
        case .otherAccount: return .otherAccount
        case .removed: return .removed
        case .running:
            if let problem { return .problem(problem) }
            if isFetching || isSending || isCatchingUp || isMerging { return .syncing }
            return outboxCount > 0 ? .waiting(outboxCount) : .upToDate
        }
    }

    private(set) var isEnabled: Bool {
        get { testIsEnabled ?? UserDefaults.standard.bool(forKey: Self.enabledKey) }
        set {
            // A test run must not switch sync on for the real outline.
            if CloudSetup.isTestRun { testIsEnabled = newValue } else { UserDefaults.standard.set(newValue, forKey: Self.enabledKey) }
        }
    }
    @ObservationIgnored private var testIsEnabled: Bool?

    /// Whether sync is on, as the menu shows it.
    var isOn: Bool { phase != .off && phase != .removed }

    func turnOn() {
        isEnabled = true
        connect()
    }

    /// Stops syncing. The outline stays here and in iCloud, and what is known
    /// of the server is kept, so sync can pick up where it was.
    func turnOff() {
        isEnabled = false
        disconnect()
        phase = .off
    }

    /// Goes on with the account the Mac is now signed in to, after the user
    /// agreed to put this outline in it.
    func useCurrentAccount() {
        guard phase == .otherAccount else { return }
        connect(acceptingOtherAccount: true)
    }

    /// Looks for changes now instead of when the system finds it convenient.
    func syncNow() {
        guard phase == .running, engine != nil else {
            if isEnabled { connect() }
            return
        }
        clearDelay()
        rejected = [:]
        problem = nil
        catchUp()
        refreshOutbox()
    }

    // The engine ends the app if it is asked to send from within one of its
    // own callbacks. An ordinary task started there counts as being
    // within it, however much later it runs. A detached one does not.

    private nonisolated static func send(_ engine: CKSyncEngine) async throws {
        try await Task.detached { try await engine.sendChanges() }.value
    }

    // MARK: Connecting

    private func disconnect() {
        startTask?.cancel()
        flushTask?.cancel()
        refreshTask?.cancel()
        retryTask?.cancel()
        sendTask?.cancel()
        sendTask = nil
        flushTask = nil
        isMerging = false
        refreshTask = nil
        engine = nil
        catchUpTask?.cancel()
        catchUpTask = nil
        isCatchingUp = false
        lastCatchUp = .distantPast
        inbox = []
        position = Position()
        heldPosition = nil
        merged = [:]
        outbox = []
        attempted = []
        refused = []
        rejected = [:]
        known = [:]
        generation += 1
        maySend = false
        isFetching = false
        isSending = false
        problem = nil
        clearDelay()
    }

    private func connect(acceptingOtherAccount: Bool = false) {
        // An outline that cannot be saved must not be sent as the user's own.
        guard CloudSetup.isAvailable, !store.isSavingBlocked else { return }
        disconnect()
        phase = .connecting
        let container = container ?? CKContainer(identifier: CloudSetup.containerID)
        self.container = container
        startTask = Task {
            var delay: TimeInterval = 5
            while !Task.isCancelled {
                do {
                    switch try await container.accountStatus() {
                    case .available:
                        let account = try await container.userRecordID().recordName
                        guard !Task.isCancelled else { return }
                        problem = nil
                        begin(with: account, in: container, acceptingOtherAccount: acceptingOtherAccount)
                        return
                    case .noAccount:
                        guard !Task.isCancelled else { return }
                        phase = .signedOut
                        return
                    case .restricted:
                        guard !Task.isCancelled else { return }
                        problem = "iCloud is not allowed on this Mac."
                        return
                    default:
                        problem = "iCloud is not ready. Aras will try again."
                    }
                } catch {
                    guard !Task.isCancelled else { return }
                    Self.log.error("No account: \(error)")
                    problem = "Aras could not reach iCloud. It will try again."
                }
                try? await Task.sleep(for: .seconds(delay))
                delay = min(delay * 2, 300)
            }
        }
    }

    private func begin(with account: String, in container: CKContainer, acceptingOtherAccount: Bool) {
        let previous = store.syncState?.account
        if let previous, previous != account, !acceptingOtherAccount {
            phase = .otherAccount
            return
        }
        if previous != account {
            store.beginSync(account: account)
        }
        position = store.syncState?.position.flatMap { try? JSONDecoder().decode(Position.self, from: $0) } ?? Position()
        let saved = position.engine.flatMap {
            try? JSONDecoder().decode(CKSyncEngine.State.Serialization.self, from: $0)
        }
        let engine = CKSyncEngine(CKSyncEngine.Configuration(
            database: container.privateCloudDatabase,
            stateSerialization: saved,
            delegate: self
        ))
        self.engine = engine
        phase = .running
        // Once the two have met, a change made against an old version is
        // refused by the server, so there is no need to read before writing.
        maySend = store.syncState?.isEmpty == false
        if saved == nil {
            engine.state.add(pendingDatabaseChanges: [.saveZone(CKRecordZone(zoneID: CloudSetup.zoneID))])
        }
        startTask = Task { await self.catchUpFirst(engine) }
        refreshOutbox()
    }

    /// Reads what is on the server, however often it takes. The first time,
    /// nothing is sent until that is done.
    private func catchUpFirst(_ engine: CKSyncEngine) async {
        var delay: TimeInterval = 5
        while !Task.isCancelled, engine === self.engine {
            if await catchUp()?.value == true {
                await flushTask?.value
                guard !Task.isCancelled, engine === self.engine else { return }
                maySend = true
                refreshOutbox()
                return
            }
            try? await Task.sleep(for: .seconds(delay))
            delay = min(delay * 2, 300)
        }
    }

    /// The copy in iCloud is gone. Sending it again could be against the
    /// user's wishes, and so would deleting what is on this Mac.
    private func stopAfterRemoval() {
        isEnabled = false
        disconnect()
        store.endSync()
        phase = .removed
    }

    // MARK: Receiving

    /// Asks the server what changed since the last time. The task says
    /// whether it got an answer.
    @discardableResult
    private func catchUp() -> Task<Bool, Never>? {
        guard phase == .running, let engine, let container else { return nil }
        if let catchUpTask { return catchUpTask }
        isCatchingUp = true
        let since = (heldPosition ?? position).zone
        let task = Task {
            defer {
                if !Task.isCancelled {
                    catchUpTask = nil
                    isCatchingUp = false
                }
            }
            do {
                let news = try await Self.changes(in: container.privateCloudDatabase, since: since)
                guard !Task.isCancelled else { return false }
                lastCatchUp = .now
                heldPosition = heldPosition ?? position
                heldPosition?.zone = news.position
                didFetch(news.incoming, deleted: news.deleted, from: engine)
                return true
            } catch {
                guard !Task.isCancelled else { return false }
                let code = (error as? CKError)?.code
                if code == .zoneNotFound || code == .userDeletedZone {
                    // Before the first sync there is no zone yet.
                    if store.syncState?.isEmpty == true { return true }
                    stopAfterRemoval()
                    return false
                }
                note(error)
                return false
            }
        }
        catchUpTask = task
        return task
    }

    @concurrent
    private nonisolated static func changes(
        in database: CKDatabase,
        since position: Data?
    ) async throws -> (incoming: [Incoming], deleted: [UUID], position: Data?) {
        var token = position.flatMap {
            try? NSKeyedUnarchiver.unarchivedObject(ofClass: CKServerChangeToken.self, from: $0)
        }
        var incoming: [Incoming] = []
        var deleted: [UUID] = []
        var hasMore = true
        while hasMore {
            do {
                let page = try await database.recordZoneChanges(inZoneWith: CloudSetup.zoneID, since: token)
                for result in page.modificationResultsByID.values {
                    // One that cannot be read now would be skipped for good.
                    if let item = Self.incoming(try result.get().record) { incoming.append(item) }
                }
                deleted += page.deletions.compactMap { UUID(uuidString: $0.recordID.recordName) }
                token = page.changeToken
                hasMore = page.moreComing
            } catch let error as CKError where error.code == .changeTokenExpired && token != nil {
                token = nil
                incoming = []
                deleted = []
            }
        }
        let data = try token.map { try NSKeyedArchiver.archivedData(withRootObject: $0, requiringSecureCoding: true) }
        return (incoming, deleted, data)
    }

    private func save(_ new: Position) {
        position = new
        if let data = try? JSONEncoder().encode(new) { store.noteSyncPosition(data) }
    }

    private func flushInbox() {
        guard flushTask == nil, !isFetching, engine != nil else { return }
        guard !inbox.isEmpty else {
            if let held = heldPosition {
                heldPosition = nil
                save(held)
            }
            return
        }
        isMerging = true
        flushTask = Task {
            while store.isBusy, !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(300))
            }
            guard !Task.isCancelled else { return }
            // The newest version of each node. The two ways in are not in step.
            var newest: [UUID: Int] = [:]
            for (index, item) in inbox.enumerated() {
                if let other = newest[item.change.id],
                   let a = inbox[other].record.modificationDate, let b = item.record.modificationDate, b < a { continue }
                newest[item.change.id] = index
            }
            let incoming = newest.values.sorted().map { inbox[$0] }
            let held = heldPosition
            inbox = []
            heldPosition = nil
            // What was about to be sent was worked out without these.
            generation += 1
            outbox = []

            if store.syncState?.isEmpty == true, incoming.contains(where: { !$0.change.isDeleted }) {
                store.removeUntouchedGuide()
            }
            await store.receive(incoming.map(\.change))
            guard !Task.isCancelled else { return }
            for item in incoming where known[item.change.id] != nil || refused.contains(item.change.id) {
                known[item.change.id] = item.record
                refused.remove(item.change.id)
            }
            for item in incoming { merged[item.change.id] = item.record.modificationDate }
            if let held { save(held) }
            generation += 1
            flushTask = nil
            isMerging = false
            noteIfUpToDate()
            refreshOutbox()
            flushInbox()
        }
    }

    /// Whether this Mac has seen this version of a node, or a newer one.
    private func isOld(_ record: CKRecord, id: UUID) -> Bool {
        guard let seen = merged[id], let new = record.modificationDate else { return false }
        return new <= seen
    }

    // MARK: Sending

    /// Works out again what there is to send, and asks the engine to send it.
    private func refreshOutbox() {
        guard engine != nil, refreshTask == nil else { return }
        refreshTask = Task {
            while !Task.isCancelled {
                let start = generation
                let savedOutline = store.outline.revision
                let changes = await store.pendingChanges()
                guard !Task.isCancelled else { return }
                guard start == generation else { continue }
                rejected = rejected.filter { id, change in
                    changes.contains { $0.id == id && $0.node == change.node && $0.isDeleted == change.isDeleted }
                }
                outbox = rejected.isEmpty ? changes : changes.filter { rejected[$0.id] == nil }
                if savedOutline == store.outline.revision { break }
            }
            guard !Task.isCancelled else { return }
            refreshTask = nil
            if outbox.isEmpty {
                noteIfUpToDate()
            } else {
                askToSend()
            }
        }
    }

    /// Whether now is a time to send. While changes from the server wait to be
    /// merged it is not, as what is in the outbox may be about to change.
    private var canSend: Bool {
        maySend && inbox.isEmpty && flushTask == nil && Date.now >= retryAt
    }

    /// Sends the outbox. The engine would do so by itself when its flag goes
    /// up, but not if the flag was up already, which it can be from an earlier
    /// launch. So this asks for it.
    private func askToSend() {
        guard sendTask == nil, let engine, canSend, !outbox.isEmpty else { return }
        sendTask = Task {
            defer { if engine === self.engine { sendTask = nil } }
            while !Task.isCancelled, canSend, !outbox.isEmpty {
                let before = batchesGiven
                engine.state.hasPendingUntrackedChanges = true
                do {
                    try await Self.send(engine)
                } catch {
                    guard !Task.isCancelled else { return }
                    // Each refused row has been dealt with in `didSend`.
                    if let error = error as? CKError, error.code != .partialFailure { delaySending(after: error) }
                    return
                }
                guard !Task.isCancelled else { return }
                if batchesGiven == before {
                    // It had other things to do. Asking at once would only repeat that.
                    delaySending(after: nil)
                    return
                }
                await refreshTask?.value
            }
        }
    }

    private func nextBatch() -> [CKRecord] {
        guard canSend else { return [] }
        var records: [CKRecord] = []
        var size = 0
        for change in outbox where !attempted.contains(change.id) {
            // Well inside what one request may hold.
            size += change.node.text.utf8.count + change.node.note.utf8.count + 500
            if !records.isEmpty, records.count == 200 || size > 700_000 { break }
            attempted.insert(change.id)
            records.append(CloudSetup.record(for: change, known: known[change.id]))
        }
        if !records.isEmpty { batchesGiven += 1 }
        return records
    }

    private func didSend(saved: [Incoming], failed: [CKSyncEngine.Event.SentRecordZoneChanges.FailedRecordSave]) {
        if !saved.isEmpty {
            generation += 1
            var ids = Set<UUID>()
            for item in saved {
                ids.insert(item.change.id)
                known[item.change.id] = item.record
                merged[item.change.id] = item.record.modificationDate
            }
            // The server took these over what it had, so anything it sent
            // before that is out of date.
            inbox.removeAll { ids.contains($0.change.id) && isOld($0.record, id: $0.change.id) }
            outbox.removeAll { ids.contains($0.id) }
            store.didUpload(saved.map(\.change))
            if rejected.isEmpty { problem = nil }
            retryDelay = 0
        }

        for failure in failed {
            let id = UUID(uuidString: failure.record.recordID.recordName)
            let error = failure.error
            switch error.code {
            case .serverRecordChanged:
                if let record = error.serverRecord, let change = CloudSetup.change(from: record) {
                    inbox.append(Incoming(change: change, record: record))
                    refused.insert(change.id)
                } else {
                    delaySending(after: error)
                }
            case .userDeletedZone:
                return stopAfterRemoval()
            case .zoneNotFound:
                guard store.syncState?.isEmpty == true else { return stopAfterRemoval() }
                engine?.state.add(pendingDatabaseChanges: [.saveZone(CKRecordZone(zoneID: CloudSetup.zoneID))])
                delaySending(after: error)
            case .unknownItem:
                // The server has none, so it is sent again as a new record.
                if let id { known[id] = nil }
                delaySending(after: error)
            case .limitExceeded, .invalidArguments, .serverRejectedRequest, .permissionFailure, .assetFileNotFound:
                Self.log.error("The server will not take a row: \(error)")
                if let change = CloudSetup.change(from: failure.record) {
                    rejected[change.id] = change
                    problem = error.code == .limitExceeded
                        ? "A row is too long for iCloud. The rest of your outline still syncs."
                        : "iCloud did not accept a row. The rest of your outline still syncs."
                }
            default:
                delaySending(after: error)
            }
        }
        flushInbox()
    }

    /// Waits before sending again, longer each time, so a server in trouble
    /// is not asked over and over.
    private func delaySending(after error: CKError?) {
        if let error { note(error) }
        guard Date.now >= retryAt else { return }
        retryDelay = max(error?.retryAfterSeconds ?? 0, min(max(retryDelay * 2, 5), 120))
        retryAt = .now + retryDelay
        retryTask?.cancel()
        retryTask = Task { [retryDelay] in
            try? await Task.sleep(for: .seconds(retryDelay + 0.1))
            guard !Task.isCancelled else { return }
            refreshOutbox()
        }
    }

    private func clearDelay() {
        retryTask?.cancel()
        retryDelay = 0
        retryAt = .distantPast
    }

    // MARK: Problems

    /// Says what is wrong if the user can do something about it. Being
    /// offline is not a problem: the changes wait.
    private func note(_ error: any Error) {
        Self.log.error("Sync: \(error)")
        guard let error = error as? CKError else { return }
        switch error.code {
        case .quotaExceeded:
            problem = "Your iCloud storage is full. Aras keeps your changes on this Mac until there is room."
        case .notAuthenticated:
            problem = "Sign in to iCloud again in System Settings."
        case .incompatibleVersion:
            problem = "This version of Aras is too old to sync."
        case .badContainer, .missingEntitlement, .permissionFailure:
            problem = "iCloud is not set up for this build of Aras."
        default:
            break
        }
    }

    private func noteIfUpToDate() {
        if maySend, outbox.isEmpty, inbox.isEmpty, rejected.isEmpty, flushTask == nil {
            lastSynced = .now
        }
    }
}

// MARK: - The engine's questions and news

extension CloudSync: CKSyncEngineDelegate {
    nonisolated func handleEvent(_ event: CKSyncEngine.Event, syncEngine: CKSyncEngine) async {
        // Records are read here, off the main thread. There can be many.
        switch event {
        case .fetchedRecordZoneChanges(let changes):
            let incoming = changes.modifications.compactMap { Self.incoming($0.record) }
            let deleted = changes.deletions.compactMap { deletion in
                deletion.recordID.zoneID == CloudSetup.zoneID ? UUID(uuidString: deletion.recordID.recordName) : nil
            }
            await didFetch(incoming, deleted: deleted, from: syncEngine)
        case .sentRecordZoneChanges(let changes):
            await didSend(
                changes.savedRecords.compactMap(Self.incoming), failed: changes.failedRecordSaves, from: syncEngine
            )
        case .stateUpdate(let update):
            guard let position = try? JSONEncoder().encode(update.stateSerialization) else { return }
            await didMove(to: position, engine: syncEngine)
        default:
            await handle(event, from: syncEngine)
        }
    }

    nonisolated func nextRecordZoneChangeBatch(
        _ context: CKSyncEngine.SendChangesContext,
        syncEngine: CKSyncEngine
    ) async -> CKSyncEngine.RecordZoneChangeBatch? {
        let records = await nextBatch(for: syncEngine)
        return records.isEmpty ? nil : CKSyncEngine.RecordZoneChangeBatch(recordsToSave: records)
    }

    private nonisolated static func incoming(_ record: CKRecord) -> Incoming? {
        guard record.recordID.zoneID == CloudSetup.zoneID else { return nil }
        return CloudSetup.change(from: record).map { Incoming(change: $0, record: record) }
    }

    /// An engine that was replaced may still have something to say.
    private func isCurrent(_ engine: CKSyncEngine) -> Bool { engine === self.engine }

    private func nextBatch(for engine: CKSyncEngine) -> [CKRecord] {
        guard isCurrent(engine) else { return [] }
        let records = nextBatch()
        if records.isEmpty { engine.state.hasPendingUntrackedChanges = false }
        return records
    }

    private func didFetch(_ incoming: [Incoming], deleted: [UUID], from engine: CKSyncEngine) {
        guard isCurrent(engine) else { return }
        inbox.append(contentsOf: incoming.filter { !isOld($0.record, id: $0.change.id) })
        // This app marks nodes as deleted and leaves the records. If one is
        // really gone, it is gone for this Mac as well.
        for id in deleted {
            guard var change = store.syncState?[id], !change.isDeleted else { continue }
            change.deletedAt = .now
            known[id] = nil
            merged[id] = nil
            inbox.append(Incoming(change: change, record: CloudSetup.record(for: change, known: nil)))
        }
        flushInbox()
    }

    private func didSend(
        _ saved: [Incoming],
        failed: [CKSyncEngine.Event.SentRecordZoneChanges.FailedRecordSave],
        from engine: CKSyncEngine
    ) {
        guard isCurrent(engine) else { return }
        didSend(saved: saved, failed: failed)
    }

    private func didMove(to position: Data, engine: CKSyncEngine) {
        guard isCurrent(engine) else { return }
        heldPosition = heldPosition ?? self.position
        heldPosition?.engine = position
        flushInbox()
    }

    private func handle(_ event: CKSyncEngine.Event, from engine: CKSyncEngine) {
        guard isCurrent(engine) else { return }
        switch event {
        case .accountChange(let change):
            if case .signIn(let user) = change.changeType, user.recordName == store.syncState?.account { return }
            // Finds out who is signed in now, and asks before going on with
            // someone else.
            connect()

        case .fetchedDatabaseChanges(let changes):
            for deletion in changes.deletions where deletion.zoneID == CloudSetup.zoneID {
                if deletion.reason == .encryptedDataReset {
                    // The user reset their keys, and what was encrypted is
                    // lost. This Mac still has it all, so it is sent again.
                    if let account = store.syncState?.account { store.beginSync(account: account) }
                    connect()
                    return
                }
                // Before anything was synced, that is an old story.
                if store.syncState?.isEmpty == false { return stopAfterRemoval() }
            }

        case .sentDatabaseChanges(let changes):
            for failure in changes.failedZoneSaves { delaySending(after: failure.error) }

        case .willFetchChanges:
            isFetching = true
        case .didFetchRecordZoneChanges(let result):
            if let error = result.error { note(error) }
        case .didFetchChanges:
            isFetching = false
            flushInbox()
            noteIfUpToDate()

        case .willSendChanges:
            isSending = true
        case .didSendChanges:
            isSending = false
            attempted = []
            flushInbox()
            refreshOutbox()

        default:
            break
        }
    }
}
