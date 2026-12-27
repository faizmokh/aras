/// What has come from the server while there was something to undo.
///
/// Undo puts back a copy of the outline from before an edit. That copy knows
/// nothing of what other devices have sent since, so before it is used, those
/// changes are made to it as well.
public struct RemoteHistory: Sendable {
    private var merges: [[OutlineMergeResult.Change]] = []

    public init() {}

    /// The point in the history to note next to a copy as it is made.
    public var mark: Int { merges.count }

    public mutating func record(_ result: OutlineMergeResult) {
        if !result.isEmpty { merges.append(result.changes) }
    }

    /// Forgets everything. Only for when no copy is left that has a mark.
    public mutating func removeAll() {
        merges = []
    }

    /// The copy with everything that came from the server since `mark`.
    /// `current` is the outline as it is now.
    ///
    /// Where an edit being undone and one from the server collide, the one
    /// from the server stays, and with it any parent that it needs.
    public func updated(_ copy: Outline, from mark: Int, current: Outline) -> Outline {
        guard mark < merges.count else { return copy }
        var outline = copy
        for changes in merges[mark...] {
            var state = OutlineSyncState()
            state.didSave(changes.compactMap { $0.before.map { SyncRecord(node: $0) } })
            let incoming = changes.compactMap { change in
                if let after = change.after { return SyncRecord(node: after) }
                return change.before.map { SyncRecord(node: $0, deletedAt: .distantPast) }
            }
            _ = state.merge(incoming, into: &outline, replayingFrom: current)
        }
        return outline
    }
}
