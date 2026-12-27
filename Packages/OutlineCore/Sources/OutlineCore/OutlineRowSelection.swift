import Foundation

/// A run of visible rows picked out as a whole, from the row it started at to
/// the row it reaches now. Rows under a selected row count as selected too,
/// since whatever is done to a row happens to everything under it.
public struct RowSelection: Equatable, Sendable {
    public var anchor: UUID
    public var head: UUID

    public init(anchor: UUID, head: UUID) {
        self.anchor = anchor
        self.head = head
    }

    public init(_ id: UUID) {
        self.init(anchor: id, head: id)
    }

    /// The indexes from anchor to head, or `nil` if either is no longer listed.
    public func range(in rows: [Outline.Row]) -> ClosedRange<Int>? {
        guard let from = rows.firstIndex(where: { $0.id == anchor }),
              let to = rows.firstIndex(where: { $0.id == head }) else { return nil }
        return min(from, to)...max(from, to)
    }

    /// Moves the head one step down or up. Rows that are selected only because
    /// a row above them is are passed over, so every step changes something.
    public mutating func extend(down: Bool, in rows: [Outline.Row], of outline: Outline) {
        guard let from = rows.firstIndex(where: { $0.id == anchor }),
              let start = rows.firstIndex(where: { $0.id == head }) else { return }
        var index = start
        if down, index >= from {
            let selected = Set(rows[from...index].map(\.id))
            repeat {
                index += 1
            } while rows.indices.contains(index) && outline.hasAncestor(of: rows[index].id, in: selected)
        } else if !down, index > from {
            let selected = Set(rows[from...index].map(\.id))
            var removed: UUID
            repeat {
                removed = rows[index].id
                index -= 1
            } while index > from && outline.hasAncestor(of: removed, in: selected)
        } else {
            index += down ? 1 : -1
        }
        if rows.indices.contains(index) {
            head = rows[index].id
        }
    }
}

extension Outline {
    /// Whether any ancestor of a node is in `ids`.
    public func hasAncestor(of id: UUID, in ids: Set<UUID>) -> Bool {
        var current = self[id]?.parentID
        while let parentID = current {
            if ids.contains(parentID) { return true }
            current = self[parentID]?.parentID
        }
        return false
    }

    /// The nodes of `ids` that are not under another of them, in the order given.
    public func topmost(of ids: [UUID]) -> [UUID] {
        let all = Set(ids)
        return ids.filter { self[$0] != nil && !hasAncestor(of: $0, in: all) }
    }

    // MARK: Editing several rows

    /// Removes the nodes and everything under them.
    public mutating func delete(_ ids: [UUID]) {
        for id in ids {
            delete(id)
        }
    }

    /// Indents each node under the sibling above it. Nodes next to each other
    /// stay siblings, and if the first cannot move the ones after it stay too.
    @discardableResult
    public mutating func indent(_ ids: [UUID]) -> Bool {
        let all = Set(ids)
        var changed = false
        for id in ids {
            guard let above = sibling(of: id, offset: -1), !all.contains(above) else { continue }
            changed = indent(id) || changed
        }
        return changed
    }

    /// Moves each node out one level, keeping their order.
    @discardableResult
    public mutating func outdent(_ ids: [UUID], root: UUID? = nil) -> Bool {
        var changed = false
        for id in ids.reversed() {
            changed = outdent(id, root: root) || changed
        }
        return changed
    }

    @discardableResult
    public mutating func moveUp(_ ids: [UUID]) -> Bool {
        let all = Set(ids)
        var changed = false
        for id in ids {
            guard let above = sibling(of: id, offset: -1), !all.contains(above) else { continue }
            changed = moveUp(id) || changed
        }
        return changed
    }

    @discardableResult
    public mutating func moveDown(_ ids: [UUID]) -> Bool {
        let all = Set(ids)
        var changed = false
        for id in ids.reversed() {
            guard let next = sibling(of: id, offset: 1), !all.contains(next) else { continue }
            changed = moveDown(id) || changed
        }
        return changed
    }

    /// Completes the tasks among the nodes, or all the nodes if none is a
    /// task. If they are all done already they are opened again.
    public mutating func toggleCompleted(_ ids: [UUID], now: Date = Date()) {
        let nodes = ids.compactMap { self[$0] }
        let tasks = nodes.filter { $0.kind == .task }
        let targets = tasks.isEmpty ? nodes : tasks
        let allDone = targets.allSatisfy(\.isCompleted)
        for node in targets where node.isCompleted == allDone {
            toggleCompleted(node.id, now: now)
        }
    }

    private func sibling(of id: UUID, offset: Int) -> UUID? {
        guard let node = self[id] else { return nil }
        let siblings = children(of: node.parentID)
        guard let index = siblings.firstIndex(where: { $0.id == id }),
              siblings.indices.contains(index + offset) else { return nil }
        return siblings[index + offset].id
    }

    // MARK: Dragging

    /// A place between two rows: under `parent`, right after the child
    /// `after`, or first if that is `nil`.
    public struct DropTarget: Equatable, Sendable {
        public var parent: UUID?
        public var after: UUID?
        /// How deep the dropped rows will show.
        public var depth: Int
    }

    /// Where rows dropped above `rows[gap]` go. The gap can belong to several
    /// levels, and `depth` picks the nearest one. The rows being moved are
    /// looked past, so rows can be dropped where they are to change their level.
    public func dropTarget(
        gap: Int,
        depth wanted: Int,
        moving ids: [UUID],
        in rows: [Row],
        root: UUID? = nil
    ) -> DropTarget {
        let moving = Set(ids)
        func stays(_ row: Row) -> Bool {
            !moving.contains(row.id) && !hasAncestor(of: row.id, in: moving)
        }
        let gap = min(max(gap, 0), rows.count)
        let before = rows[..<gap]
        guard let previous = before.last(where: stays) else {
            return DropTarget(parent: root, after: nil, depth: 0)
        }
        // A collapsed row would swallow what is dropped in it.
        let isClosed = self[previous.id]?.isCollapsed == true && hasChildren(previous.id)
        let deepest = previous.depth + (isClosed ? 0 : 1)
        let shallowest = min(rows[gap...].first(where: stays)?.depth ?? 0, deepest)
        let depth = min(max(wanted, shallowest), deepest)
        if depth == previous.depth + 1 {
            return DropTarget(parent: previous.id, after: nil, depth: depth)
        }
        let sibling = before.last { $0.depth == depth && stays($0) }
        return DropTarget(parent: sibling.flatMap { self[$0.id]?.parentID } ?? root, after: sibling?.id, depth: depth)
    }

    /// Moves nodes to a drop target, keeping their order. Returns `false` and
    /// changes nothing if they are there already or the target is inside them.
    @discardableResult
    public mutating func move(_ ids: [UUID], to target: DropTarget) -> Bool {
        guard !ids.isEmpty else { return false }
        if let parent = target.parent {
            let moving = Set(ids)
            guard self[parent] != nil, !moving.contains(parent), !hasAncestor(of: parent, in: moving) else {
                return false
            }
        }
        let siblings = children(of: target.parent).map(\.id)
        let start = target.after.flatMap { siblings.firstIndex(of: $0) }.map { $0 + 1 } ?? 0
        if siblings[start...].starts(with: ids) { return false }

        var after = target.after
        for id in ids {
            let others = children(of: target.parent).map(\.id).filter { $0 != id }
            let index = after.flatMap { others.firstIndex(of: $0) }.map { $0 + 1 } ?? 0
            move(id, toParent: target.parent, at: index)
            after = id
        }
        return true
    }

    // MARK: Copying

    /// The nodes and everything under them, each parent before its children.
    /// The nodes asked for have no parent in the result.
    public func subtrees(of ids: [UUID]) -> [OutlineNode] {
        var result: [OutlineNode] = []
        func add(_ node: OutlineNode) {
            result.append(node)
            children(of: node.id).forEach(add)
        }
        for id in ids {
            guard var node = self[id] else { continue }
            node.parentID = nil
            add(node)
        }
        return result
    }

    /// The nodes and everything under them as a Markdown list. With `dueDates`,
    /// an open or completed task's date ends its line, as in `@2027-01-05`.
    public func markdown(of ids: [UUID], dueDates: Bool = false) -> String {
        var lines: [String] = []
        func add(_ node: OutlineNode, depth: Int) {
            var line = String(repeating: "  ", count: depth) + "-"
            if node.kind == .task {
                line += node.isCompleted ? " [x]" : " [ ]"
            }
            if !node.text.isEmpty {
                line += " " + node.text.split(whereSeparator: \.isNewline).joined(separator: " ")
            }
            if dueDates, node.kind == .task, let due = node.dueDate {
                line += " @" + ISODay.string(from: due)
            }
            lines.append(line)
            if node.hasNote {
                // Lined up with the text, so Markdown reads the note as part of the item.
                let indent = String(repeating: "  ", count: depth + 1)
                lines += node.note.split(whereSeparator: \.isNewline)
                    .filter { !$0.allSatisfy(\.isWhitespace) }
                    .map { indent + $0 }
            }
            for child in children(of: node.id) {
                add(child, depth: depth + 1)
            }
        }
        for id in ids {
            if let node = self[id] {
                add(node, depth: 0)
            }
        }
        return lines.joined(separator: "\n")
    }

    /// Adds copies of nodes from `subtrees(of:)` under `parent`, starting at
    /// `index`. The copies get new ids. Returns the ids of the topmost ones.
    public mutating func insertCopies(of nodes: [OutlineNode], parent: UUID?, at index: Int) -> [UUID] {
        var copies: [UUID: UUID] = [:]
        var topmost: [UUID] = []
        for node in nodes {
            let newParent = node.parentID.flatMap { copies[$0] }
            let isTop = newParent == nil
            let id = insert(
                copying: node,
                parent: newParent ?? parent,
                at: isTop ? index + topmost.count : nil
            )
            copies[node.id] = id
            if isTop {
                topmost.append(id)
            }
        }
        return topmost
    }
}
