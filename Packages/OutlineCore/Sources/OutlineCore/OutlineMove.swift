import Foundation

/// Sending rows to another parent, wherever it is in the outline.
extension Outline {
    /// Whether `parent`, or the top level for `nil`, can take the nodes. It
    /// cannot be one of them or under one, or already hold them all.
    public func canMove(_ ids: [UUID], under parent: UUID?) -> Bool {
        let moving = Set(ids)
        if let parent {
            guard self[parent] != nil, !moving.contains(parent), !hasAncestor(of: parent, in: moving) else {
                return false
            }
        }
        return ids.contains { self[$0].map { $0.parentID != parent } ?? false }
    }

    /// The first rows that match a search and can take the nodes, in outline order.
    public func destinations(for ids: [UUID], matching search: OutlineSearch, limit: Int) -> [UUID] {
        // The parent they share may be found too, and is then left out.
        let found = firstMatches(matching: search, limit: limit + 1, excluding: Set(ids))
        return Array(found.filter { canMove(ids, under: $0) }.prefix(limit))
    }

    /// Moves the nodes to the end of a parent's children, keeping their order.
    @discardableResult
    public mutating func move(_ ids: [UUID], toEndOf parent: UUID?) -> Bool {
        guard canMove(ids, under: parent) else { return false }
        let moving = Set(ids)
        let last = children(of: parent).last { !moving.contains($0.id) }
        return move(ids, to: DropTarget(parent: parent, after: last?.id, depth: 0))
    }
}
