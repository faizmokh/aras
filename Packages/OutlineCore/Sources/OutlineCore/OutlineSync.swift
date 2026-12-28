import Foundation

/// What a merge did to the outline.
public struct OutlineMergeResult: Equatable, Sendable {
    /// A node before and after. It is `nil` where there was none.
    struct Change: Equatable, Sendable {
        var before: OutlineNode?
        var after: OutlineNode?
    }

    /// The rows added to hold text that could not be merged.
    public internal(set) var copies: [UUID] = []
    var changes: [Change] = []

    public var isEmpty: Bool { changes.isEmpty }
}

/// What this device knows of the server's copy of the outline, and the rules
/// for bringing the two together. It knows nothing of CloudKit.
///
/// What is left to send is worked out by comparing the outline with the last
/// synced version of each node, not by recording edits as they are made. An
/// undo or a restored backup, which swaps the whole outline, is therefore
/// sent like any other change.
///
/// The state only makes sense next to the outline it was saved with. Paired
/// with an empty outline, it reads as if every node had been deleted.
public struct OutlineSyncState: Equatable, Sendable {
    /// What goes in the file next to the records themselves.
    struct Extras: Codable {
        var deletedAt: [String: Date] = [:]
        var adopted: [String: UUID] = [:]
        var account: String?
        var position: Data?
    }

    /// The last version of each node that this device and the server agreed on.
    private var records: [UUID: SyncRecord] = [:]
    /// How many of `records` are not deleted.
    private var liveCount = 0
    /// Nodes shown at the top level because their parent has not arrived, and
    /// that parent. They are not to be sent as moved.
    private var adopted: [UUID: UUID] = [:]

    /// Whose copy on the server this is about. Next to the records of another
    /// account it would be read as edits and deletions made here.
    public private(set) var account: String?
    /// How far the changes on the server have been read, as the sync engine
    /// keeps it. It must never be ahead of `records`: changes it skips would
    /// not arrive again. Behind is fine, since a change can be merged twice.
    public var position: Data?

    public init(account: String? = nil) {
        self.account = account
    }

    /// Whether nothing has been synced yet.
    public var isEmpty: Bool { records.isEmpty }

    /// The last synced version of a node.
    public subscript(id: UUID) -> SyncRecord? { records[id] }

    // MARK: Storing

    init(nodes: [OutlineNode], extras: Extras) {
        records.reserveCapacity(nodes.count)
        for node in nodes {
            store(SyncRecord(node: node, deletedAt: extras.deletedAt[node.id.uuidString]))
        }
        for (id, parent) in extras.adopted {
            if let id = UUID(uuidString: id) { adopted[id] = parent }
        }
        account = extras.account
        position = extras.position
    }

    var extras: Extras {
        var extras = Extras(account: account, position: position)
        for (id, record) in records {
            if let date = record.deletedAt { extras.deletedAt[id.uuidString] = date }
        }
        for (id, parent) in adopted { extras.adopted[id.uuidString] = parent }
        return extras
    }

    var count: Int { records.count }

    func forEachNode(_ body: (OutlineNode) -> Void) {
        for record in records.values { body(record.node) }
    }

    // MARK: Sending

    /// What the server has yet to hear about. Parents come before their
    /// children, and deletions last with children before their parents, so
    /// that a device that reads half of it finds no node without its parent.
    public func pendingChanges(in outline: Outline, now: Date = Date()) -> [SyncRecord] {
        var changes: [SyncRecord] = []
        var liveSeen = 0
        outline.forEachNode { node in
            guard let known = records[node.id] else {
                changes.append(SyncRecord(node: synced(node)))
                return
            }
            if known.isDeleted {
                changes.append(SyncRecord(node: synced(node)))
                return
            }
            liveSeen += 1
            if !known.node.isSynced(with: node) {
                let node = synced(node)
                if !known.node.isSynced(with: node) {
                    changes.append(SyncRecord(node: node))
                }
            }
        }
        if liveSeen < liveCount {
            var deleted: [SyncRecord] = []
            var visited = Set<UUID>()
            for (id, record) in records where !record.isDeleted && !outline.contains(id) {
                var path: [SyncRecord] = []
                var next: SyncRecord? = record
                while let current = next, !current.isDeleted, !outline.contains(current.id),
                      visited.insert(current.id).inserted {
                    path.append(SyncRecord(node: current.node, deletedAt: now))
                    next = current.node.parentID.flatMap { records[$0] }
                }
                deleted.append(contentsOf: path.reversed())
            }
            changes.append(contentsOf: deleted.reversed())
        }
        return changes
    }

    /// Notes that the server has taken these records as they are.
    public mutating func didSave(_ saved: [SyncRecord]) {
        for record in saved { store(record) }
    }

    private mutating func store(_ record: SyncRecord) {
        let previous = records.updateValue(record, forKey: record.id)
        if let previous, !previous.isDeleted { liveCount -= 1 }
        if !record.isDeleted { liveCount += 1 }
    }

    /// The node with the parent it belongs under, if that has not arrived yet.
    private func synced(_ node: OutlineNode) -> OutlineNode {
        guard !adopted.isEmpty, node.parentID == nil, let parent = adopted[node.id],
              records[node.id]?.node.sortKey == node.sortKey else { return node }
        var node = node
        node.parentID = parent
        return node
    }

    // MARK: Receiving

    /// Brings records from the server into the outline, keeping what this
    /// device has not sent yet. Give it everything from one fetch at once, or
    /// the server's version of a record that it refused to overwrite. A record
    /// must not be older than the one last seen here.
    ///
    /// Returns what it did to the outline.
    @discardableResult
    public mutating func merge(_ incoming: [SyncRecord], into outline: inout Outline) -> OutlineMergeResult {
        merge(incoming, into: &outline, replayingFrom: nil)
    }

    /// With `current`, this replays a merge that has been made already on an
    /// older copy of the outline. What came from the server then always wins,
    /// and a parent the copy lacks is taken from `current`.
    mutating func merge(
        _ incoming: [SyncRecord],
        into outline: inout Outline,
        replayingFrom current: Outline?
    ) -> OutlineMergeResult {
        var result = OutlineMergeResult()
        guard !incoming.isEmpty else { return result }
        var work = Work(current: current)
        work.upserts.reserveCapacity(incoming.count)
        records.reserveCapacity(records.count + incoming.count)

        // Try again to place the nodes that were waiting for a parent.
        for id in Array(adopted.keys) {
            if let node = outline[id] {
                let placed = synced(node)
                if placed.parentID != nil { work.upserts[id] = placed }
            }
        }

        // The same record twice: the later one is newer.
        var last: [UUID: Int] = [:]
        last.reserveCapacity(incoming.count)
        for (index, record) in incoming.enumerated() { last[record.id] = index }
        for (index, record) in incoming.enumerated() where last[record.id] == index {
            receive(record, outline: outline, work: &work)
        }
        adopted = [:]

        settleParents(outline: outline, work: &work)
        breakLoops(outline: outline, work: &work)

        let arrived = arrivals(outline: outline, work: work)
        if current != nil {
            outline.apply(work.upserts, removing: work.removals)
            return result
        }

        var before: [UUID: OutlineNode?] = [:]
        before.reserveCapacity(work.upserts.count + work.removals.count)
        for id in work.upserts.keys { before.updateValue(outline[id], forKey: id) }
        for id in work.removals.keys { before.updateValue(outline[id], forKey: id) }
        outline.apply(work.upserts, removing: work.removals)
        for (parent, arrivals) in arrived {
            let moved = outline.separateRuns(under: parent, arrivals: arrivals) { records[$0] == nil }
            for node in moved where before[node.id] == nil { before.updateValue(node, forKey: node.id) }
        }
        result.copies = addCopies(work.leftovers, to: &outline)
        for id in result.copies { before.updateValue(nil, forKey: id) }
        for (id, old) in before {
            let new = outline[id]
            if old != new { result.changes.append(.init(before: old, after: new)) }
        }
        return result
    }

    private struct Work {
        /// Set when a merge is replayed on an older copy.
        var current: Outline?
        /// Nodes to add or change, as they are to be.
        var upserts: [UUID: OutlineNode] = [:]
        /// Nodes to remove, as they would be if something brings them back.
        var removals: [UUID: OutlineNode] = [:]
        var leftovers: [(id: UUID, text: String, note: String)] = []
    }

    /// Settles one node against the server, looking at nothing around it.
    private mutating func receive(_ record: SyncRecord, outline: Outline, work: inout Work) {
        let id = record.id
        let base = records[id]
        let local = outline[id].map(synced)
        store(record)

        guard let local else {
            if record.isDeleted { return }
            // Deleted here. It stays so unless it was edited elsewhere.
            if let base, !base.isDeleted, base.node.hasSameContent(as: record.node) { return }
            work.upserts[id] = record.node
            return
        }

        if let base, !base.isDeleted, !record.isDeleted, base.node.isSynced(with: local) {
            // Unchanged here, which is how most records find it.
            var node = record.node
            node.isCollapsed = local.isCollapsed
            work.upserts[id] = node
            return
        }

        let merge = NodeMerge(base: base?.node, local: local, server: record.node, serverWins: work.current != nil)
        if let deletedAt = record.deletedAt {
            let isKept = if work.current != nil {
                false
            } else if let base {
                base.isDeleted || !base.node.hasSameContent(as: local)
            } else {
                local.modifiedAt > deletedAt
            }
            if !isKept {
                work.upserts[id] = nil
                work.removals[id] = merge.node
                return
            }
        }
        work.upserts[id] = merge.node
        if let leftover = merge.leftover {
            work.leftovers.append((id, leftover.text, leftover.note))
        }
    }

    /// Makes sure every node that stays has its parent, by keeping or bringing
    /// back parents that were deleted.
    private mutating func settleParents(outline: Outline, work: inout Work) {
        var waiting = Array(work.upserts.keys)
        for id in Array(work.removals.keys) {
            let hasSurvivor = outline.anyChild(of: id) { child in
                if work.removals[child] != nil { return false }
                return work.upserts[child].map { $0.parentID == id } ?? true
            }
            if hasSurvivor, let node = work.removals.removeValue(forKey: id) {
                work.upserts[id] = node
                waiting.append(id)
            }
        }
        while let id = waiting.popLast() {
            guard let parent = work.upserts[id]?.parentID, work.upserts[parent] == nil else { continue }
            if let node = work.removals.removeValue(forKey: parent) {
                work.upserts[parent] = node
                waiting.append(parent)
            } else if outline.contains(parent) {
                continue
            } else if let node = work.current?[parent] ?? records[parent]?.node {
                work.upserts[parent] = node
                waiting.append(parent)
            } else {
                adopted[id] = parent
                work.upserts[id]?.parentID = nil
            }
        }
    }

    /// Two moves that are fine apart can put nodes inside each other. Every
    /// device then moves the same one of them, the one with the lowest id, to
    /// the top level.
    private func breakLoops(outline: Outline, work: inout Work) {
        var safe = Set<UUID>()
        safe.reserveCapacity(work.upserts.count)
        for (start, node) in work.upserts where node.parentID != nil {
            if outline.contains(start), outline.parentID(of: start) == node.parentID { continue }
            var path: [UUID] = []
            var onPath = Set<UUID>()
            var next: UUID? = start
            while let id = next, !safe.contains(id) {
                if onPath.insert(id).inserted {
                    path.append(id)
                    next = if let node = work.upserts[id] { node.parentID } else { outline.parentID(of: id) }
                    continue
                }
                let loop = path[path.firstIndex(of: id)!...]
                let lowest = loop.min { $0.uuidString < $1.uuidString }!
                if var node = work.upserts[lowest] ?? outline[lowest] {
                    node.parentID = nil
                    work.upserts[lowest] = node
                }
                break
            }
            safe.formUnion(path)
        }
    }

    /// The nodes that the server puts somewhere new, by the parent they get.
    private func arrivals(outline: Outline, work: Work) -> [UUID?: Set<UUID>] {
        var arrived: [UUID?: Set<UUID>] = [:]
        for (id, node) in work.upserts
        where !outline.contains(id) || outline.parentID(of: id) != node.parentID || outline.sortKey(of: id) != node.sortKey {
            arrived[node.parentID, default: []].insert(id)
        }
        return arrived
    }

    /// Puts text that could not be merged in a row of its own, below the row
    /// it was written in.
    private func addCopies(
        _ leftovers: [(id: UUID, text: String, note: String)],
        to outline: inout Outline
    ) -> [UUID] {
        var added: [UUID] = []
        for leftover in leftovers {
            guard let original = outline[leftover.id] else { continue }
            var attempt = 0
            while true {
                let id = NodeMerge.copyID(of: leftover.id, text: leftover.text, note: leftover.note, attempt: attempt)
                if let existing = outline[id] {
                    if existing.text == leftover.text, existing.note == leftover.note { break }
                } else if records[id] == nil {
                    outline.insert(
                        OutlineNode(id: id, text: leftover.text, note: leftover.note, kind: original.kind),
                        below: leftover.id
                    )
                    added.append(id)
                    break
                }
                attempt += 1
            }
        }
        return added
    }
}
