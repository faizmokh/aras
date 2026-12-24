import Foundation

/// The whole outline as a value: every node plus the order of each node's children.
/// All editing operations live here so every platform shares them.
public struct Outline: Equatable, Sendable {
    /// A node as it appears in the flattened, visible list.
    public struct Row: Hashable, Sendable {
        public let id: UUID
        public let depth: Int
    }

    private var nodes: [UUID: OutlineNode] = [:]
    /// Ordered child ids for each parent. The `nil` key holds the top level.
    private var childIDs: [UUID?: [UUID]] = [:]

    public init(nodes list: [OutlineNode] = []) {
        for node in list {
            nodes[node.id] = node
        }
        let sorted = list.sorted { ($0.sortKey, $0.id.uuidString) < ($1.sortKey, $1.id.uuidString) }
        for node in sorted {
            var parent = node.parentID
            if let id = parent, nodes[id] == nil {
                // The parent is missing, so keep the node reachable at the top level.
                parent = nil
                nodes[node.id]?.parentID = nil
            }
            childIDs[parent, default: []].append(node.id)
        }
    }

    // MARK: Reading

    public var allNodes: [OutlineNode] { Array(nodes.values) }
    public var isEmpty: Bool { nodes.isEmpty }

    public subscript(id: UUID) -> OutlineNode? { nodes[id] }

    public func children(of parent: UUID?) -> [OutlineNode] {
        ids(parent).compactMap { nodes[$0] }
    }

    public func hasChildren(_ id: UUID) -> Bool {
        !ids(id).isEmpty
    }

    /// The ancestors of a node, outermost first, not including the node.
    public func ancestors(of id: UUID) -> [OutlineNode] {
        var result: [OutlineNode] = []
        var current = nodes[id]?.parentID
        while let parentID = current, let parent = nodes[parentID] {
            result.append(parent)
            current = parent.parentID
        }
        return result.reversed()
    }

    public func isDescendant(_ id: UUID, of ancestor: UUID) -> Bool {
        var current = nodes[id]?.parentID
        while let parentID = current {
            if parentID == ancestor { return true }
            current = nodes[parentID]?.parentID
        }
        return false
    }

    /// The rows shown under `root`, in display order, skipping collapsed subtrees.
    public func visibleRows(root: UUID? = nil) -> [Row] {
        var rows: [Row] = []
        func walk(_ parent: UUID?, depth: Int) {
            for id in ids(parent) {
                rows.append(Row(id: id, depth: depth))
                if nodes[id]?.isCollapsed == false {
                    walk(id, depth: depth + 1)
                }
            }
        }
        walk(root, depth: 0)
        return rows
    }

    // MARK: Editing

    /// Adds a node under `parent`. A `nil` index appends it.
    @discardableResult
    public mutating func insert(
        text: String = "",
        kind: OutlineNode.Kind = .bullet,
        parent: UUID? = nil,
        at index: Int? = nil
    ) -> UUID {
        let node = OutlineNode(text: text, kind: kind)
        nodes[node.id] = node
        place(node.id, under: parent, at: index)
        return node.id
    }

    public mutating func setText(_ text: String, for id: UUID) {
        guard nodes[id] != nil, nodes[id]?.text != text else { return }
        nodes[id]?.text = text
        touch(id)
    }

    public mutating func setKind(_ kind: OutlineNode.Kind, for id: UUID) {
        guard nodes[id] != nil else { return }
        nodes[id]?.kind = kind
        touch(id)
    }

    public mutating func toggleCompleted(_ id: UUID, now: Date = Date()) {
        guard let node = nodes[id] else { return }
        nodes[id]?.completedAt = node.isCompleted ? nil : now
        touch(id)
    }

    public mutating func toggleCollapsed(_ id: UUID) {
        guard let node = nodes[id], hasChildren(id) else { return }
        nodes[id]?.isCollapsed = !node.isCollapsed
        touch(id)
    }

    /// Moves a node to `index` among the children of `parent`. The index counts
    /// the siblings without the moved node. Refuses moves that would make a cycle.
    @discardableResult
    public mutating func move(_ id: UUID, toParent parent: UUID?, at index: Int? = nil) -> Bool {
        guard nodes[id] != nil else { return false }
        if let parent {
            guard nodes[parent] != nil, parent != id, !isDescendant(parent, of: id) else { return false }
        }
        detach(id)
        place(id, under: parent, at: index)
        touch(id)
        return true
    }

    /// Makes the node the last child of the sibling above it.
    @discardableResult
    public mutating func indent(_ id: UUID) -> Bool {
        guard let node = nodes[id] else { return false }
        let siblings = ids(node.parentID)
        guard let index = siblings.firstIndex(of: id), index > 0 else { return false }
        let newParent = siblings[index - 1]
        move(id, toParent: newParent)
        nodes[newParent]?.isCollapsed = false
        return true
    }

    /// Makes the node the next sibling of its parent. It never leaves `root`.
    @discardableResult
    public mutating func outdent(_ id: UUID, root: UUID? = nil) -> Bool {
        guard let parentID = nodes[id]?.parentID, parentID != root, let parent = nodes[parentID] else {
            return false
        }
        guard let parentIndex = ids(parent.parentID).firstIndex(of: parentID) else { return false }
        return move(id, toParent: parent.parentID, at: parentIndex + 1)
    }

    @discardableResult
    public mutating func moveUp(_ id: UUID) -> Bool {
        guard let node = nodes[id], let index = ids(node.parentID).firstIndex(of: id), index > 0 else {
            return false
        }
        return move(id, toParent: node.parentID, at: index - 1)
    }

    @discardableResult
    public mutating func moveDown(_ id: UUID) -> Bool {
        guard let node = nodes[id] else { return false }
        let siblings = ids(node.parentID)
        guard let index = siblings.firstIndex(of: id), index < siblings.count - 1 else { return false }
        return move(id, toParent: node.parentID, at: index + 1)
    }

    /// Splits a node at the caret, as Return does. Returns the node the caret
    /// should land in, at offset zero.
    public mutating func split(_ id: UUID, atUTF16Offset offset: Int) -> UUID {
        guard let node = nodes[id] else { return id }
        let text = node.text
        let clamped = min(max(offset, 0), text.utf16.count)
        let siblingIndex = ids(node.parentID).firstIndex(of: id) ?? 0

        if clamped == 0, !text.isEmpty {
            // The caret is at the start, so open an empty row above.
            insert(kind: node.kind, parent: node.parentID, at: siblingIndex)
            return id
        }

        let cut = String.Index(utf16Offset: clamped, in: text)
        let tail = String(text[cut...])
        setText(String(text[..<cut]), for: id)

        if tail.isEmpty, hasChildren(id), !node.isCollapsed {
            return insert(kind: node.kind, parent: id, at: 0)
        }
        return insert(text: tail, kind: node.kind, parent: node.parentID, at: siblingIndex + 1)
    }

    /// Joins a childless node onto the row above it, as Backspace at the start
    /// of a row does. Returns the row that received the text and the caret offset.
    public mutating func mergeWithPrevious(_ id: UUID, root: UUID? = nil) -> (id: UUID, utf16Offset: Int)? {
        guard let node = nodes[id], !hasChildren(id) else { return nil }
        let rows = visibleRows(root: root)
        guard let index = rows.firstIndex(where: { $0.id == id }), index > 0 else { return nil }
        let targetID = rows[index - 1].id
        guard let target = nodes[targetID] else { return nil }
        setText(target.text + node.text, for: targetID)
        delete(id)
        return (targetID, target.text.utf16.count)
    }

    /// Removes a node and everything under it.
    public mutating func delete(_ id: UUID) {
        guard nodes[id] != nil else { return }
        for child in ids(id) {
            delete(child)
        }
        detach(id)
        childIDs[id] = nil
        nodes[id] = nil
    }

    // MARK: Private

    private func ids(_ parent: UUID?) -> [UUID] {
        childIDs[parent] ?? []
    }

    private mutating func touch(_ id: UUID) {
        nodes[id]?.modifiedAt = Date()
    }

    private mutating func detach(_ id: UUID) {
        guard let node = nodes[id] else { return }
        childIDs[node.parentID]?.removeAll { $0 == id }
    }

    private mutating func place(_ id: UUID, under parent: UUID?, at index: Int?) {
        var siblings = ids(parent)
        let position = min(max(index ?? siblings.count, 0), siblings.count)
        let lower = position > 0 ? nodes[siblings[position - 1]]?.sortKey : nil
        let upper = position < siblings.count ? nodes[siblings[position]]?.sortKey : nil
        siblings.insert(id, at: position)
        childIDs[parent] = siblings
        nodes[id]?.parentID = parent
        nodes[id]?.sortKey = FractionalIndex.key(between: lower, and: upper)
    }
}
