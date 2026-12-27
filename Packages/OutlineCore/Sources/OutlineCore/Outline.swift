import Foundation

/// The whole outline as a value: every node plus the order of each node's children.
/// All editing operations live here so every platform shares them.
public struct Outline: Equatable, Sendable {
    /// A node as it appears in the flattened, visible list.
    public struct Row: Hashable, Sendable {
        public let id: UUID
        public let depth: Int

        public init(id: UUID, depth: Int) {
            self.id = id
            self.depth = depth
        }
    }

    // Nodes live in arrays, each at a slot that it keeps for as long as it
    // exists. Walking the outline is then a matter of following slot numbers.
    // The arrays an edit writes to are kept in pieces, so a copy kept for
    // undo shares all but the piece that the edit changes.

    /// Where each node is in the arrays below.
    private var slotOf: [UUID: Int] = [:]
    private var ids: ContiguousArray<UUID> = []
    private var records = ChunkedArray<OutlineNode>()
    /// The slots of each node's children, in order.
    private var below: ContiguousArray<ContiguousArray<Int>> = []
    /// Each node's text and note as a search reads them, kept up to date with both.
    private var searchable = ChunkedArray<SearchableText>()
    /// The slots of the top level, in order.
    private var top: ContiguousArray<Int> = []
    /// Slots whose nodes were deleted, for the next nodes to take.
    private var freeSlots: [Int] = []
    /// Goes up with every change, so a caller can tell that an edit did
    /// something without comparing two outlines. It is not part of equality.
    public private(set) var revision = 0

    /// Two outlines are equal when they hold the same nodes in the same order.
    public static func == (lhs: Outline, rhs: Outline) -> Bool {
        guard lhs.slotOf.count == rhs.slotOf.count,
              lhs.top.elementsEqual(rhs.top, by: { lhs.ids[$0] == rhs.ids[$1] }) else { return false }
        for (id, slot) in lhs.slotOf {
            guard let other = rhs.slotOf[id], lhs.records[slot] == rhs.records[other],
                  lhs.below[slot].elementsEqual(rhs.below[other], by: { lhs.ids[$0] == rhs.ids[$1] }) else {
                return false
            }
        }
        return true
    }

    public init(nodes list: [OutlineNode] = []) {
        slotOf.reserveCapacity(list.count)
        ids.reserveCapacity(list.count)
        records.reserveCapacity(list.count)
        below.reserveCapacity(list.count)
        searchable.reserveCapacity(list.count)
        for node in list {
            if let slot = slotOf[node.id] {
                // The same id twice: the later node wins.
                records[slot] = node
                searchable[slot] = SearchableText(node.text, note: node.note)
            } else {
                addSlot(for: node)
            }
        }
        for slot in records.indices {
            if let parent = records[slot].parentID {
                if let parentSlot = slotOf[parent] {
                    below[parentSlot].append(slot)
                    continue
                }
                // The parent is missing, so keep the node reachable at the top level.
                records[slot].parentID = nil
            }
            top.append(slot)
        }
        // A file this app wrote lists siblings in order already.
        Self.sortBySortKey(&top, records: records, ids: ids)
        for slot in below.indices where below[slot].count > 1 {
            Self.sortBySortKey(&below[slot], records: records, ids: ids)
        }
    }

    /// Puts siblings in order. Two share a sort key only after a sync
    /// conflict, and the id then breaks the tie.
    private static func sortBySortKey(
        _ slots: inout ContiguousArray<Int>,
        records: ChunkedArray<OutlineNode>,
        ids: ContiguousArray<UUID>
    ) {
        func isBefore(_ a: Int, _ b: Int) -> Bool {
            let first = records[a].sortKey
            let second = records[b].sortKey
            return first != second ? first < second : ids[a].uuidString < ids[b].uuidString
        }
        var isSorted = true
        for index in slots.indices.dropFirst() where !isBefore(slots[index - 1], slots[index]) {
            isSorted = false
            break
        }
        if !isSorted {
            slots.sort(by: isBefore)
        }
    }

    // MARK: Reading

    public var allNodes: [OutlineNode] { slotOf.values.map { records[$0] } }
    public var isEmpty: Bool { slotOf.isEmpty }
    public var count: Int { slotOf.count }

    /// Calls `body` with every node, each parent before its children and
    /// siblings in order, without copying any of them.
    func forEachNode(_ body: (OutlineNode) -> Void) {
        var reached = 0
        var waiting = ContiguousArray(top.reversed())
        while let slot = waiting.popLast() {
            body(records[slot])
            reached += 1
            waiting.append(contentsOf: below[slot].reversed())
        }
        // Nodes that are each other's ancestors hang from nothing. They are
        // not shown, but they are kept.
        if reached < slotOf.count {
            var seen = Set<Int>()
            waiting = ContiguousArray(top.reversed())
            while let slot = waiting.popLast() {
                seen.insert(slot)
                waiting.append(contentsOf: below[slot])
            }
            for slot in slotOf.values.sorted() where !seen.contains(slot) {
                body(records[slot])
            }
        }
    }

    public subscript(id: UUID) -> OutlineNode? { slotOf[id].map { records[$0] } }

    public func children(of parent: UUID?) -> [OutlineNode] {
        slots(under: parent).map { records[$0] }
    }

    public func hasChildren(_ id: UUID) -> Bool {
        !slots(under: id).isEmpty
    }

    public func childCount(of id: UUID) -> Int {
        slots(under: id).count
    }

    /// How many tasks sit anywhere under a node, and how many of them are done.
    public func taskProgress(under id: UUID) -> (completed: Int, total: Int) {
        func count(_ children: ContiguousArray<Int>) -> (completed: Int, total: Int) {
            var completed = 0
            var total = 0
            for slot in children {
                if records[slot].kind == .task {
                    total += 1
                    completed += records[slot].isCompleted ? 1 : 0
                }
                if !below[slot].isEmpty {
                    let nested = count(below[slot])
                    completed += nested.completed
                    total += nested.total
                }
            }
            return (completed, total)
        }
        return count(slots(under: id))
    }

    /// The same count, remembering every subtree it walks in `cache`. Rows
    /// nested in each other then share one walk. The cache is only good for
    /// the outline as it is now, so empty it after any change.
    public func taskProgress(
        under id: UUID,
        cache: inout [UUID: (completed: Int, total: Int)]
    ) -> (completed: Int, total: Int) {
        if let known = cache[id] { return known }
        var completed = 0
        var total = 0
        for slot in slots(under: id) {
            if records[slot].kind == .task {
                total += 1
                completed += records[slot].isCompleted ? 1 : 0
            }
            if !below[slot].isEmpty {
                let nested = taskProgress(under: ids[slot], cache: &cache)
                completed += nested.completed
                total += nested.total
            }
        }
        cache[id] = (completed, total)
        return (completed, total)
    }

    /// The ancestors of a node, outermost first, not including the node.
    public func ancestors(of id: UUID) -> [OutlineNode] {
        var result: [OutlineNode] = []
        var current = self[id]?.parentID
        while let parentID = current, let parent = self[parentID] {
            result.append(parent)
            current = parent.parentID
        }
        return result.reversed()
    }

    public func isDescendant(_ id: UUID, of ancestor: UUID) -> Bool {
        var current = self[id]?.parentID
        while let parentID = current {
            if parentID == ancestor { return true }
            current = self[parentID]?.parentID
        }
        return false
    }

    /// The rows shown under `root`, in display order, skipping collapsed subtrees.
    public func visibleRows(root: UUID? = nil) -> [Row] {
        var rows: [Row] = []
        func walk(_ children: ContiguousArray<Int>, depth: Int) {
            for slot in children {
                rows.append(Row(id: ids[slot], depth: depth))
                // Most rows have no children, and those need no look at the
                // node to learn whether it is collapsed.
                if !below[slot].isEmpty, !records[slot].isCollapsed {
                    walk(below[slot], depth: depth + 1)
                }
            }
        }
        walk(slots(under: root), depth: 0)
        return rows
    }

    /// The rows under `root` that match a search, each with its ancestors so it
    /// keeps its place in the outline. Collapsed subtrees are searched too.
    /// Rows in `keeping` are shown whether they match or not.
    public func visibleRows(root: UUID? = nil, matching search: OutlineSearch, keeping: Set<UUID> = []) -> [Row] {
        self.search(root: root, matching: search, keeping: keeping).rows
    }

    /// The rows of a search and the number of them that match, from one pass
    /// over the outline. The rows are as `visibleRows(root:matching:keeping:)`
    /// gives them.
    public func search(
        root: UUID? = nil,
        matching search: OutlineSearch,
        keeping: Set<UUID> = []
    ) -> (rows: [Row], matchCount: Int) {
        var rows: [Row] = []
        var matchCount = 0
        func walk(_ children: ContiguousArray<Int>, depth: Int) {
            for slot in children {
                // The row goes in before its children and comes out again if
                // neither it nor anything under it is to be shown.
                let mark = rows.count
                rows.append(Row(id: ids[slot], depth: depth))
                let matches = search.matches(searchable[slot])
                if matches {
                    matchCount += 1
                }
                if !below[slot].isEmpty {
                    walk(below[slot], depth: depth + 1)
                }
                if !matches, rows.count == mark + 1, !keeping.contains(ids[slot]) {
                    rows.removeLast()
                }
            }
        }
        walk(slots(under: root), depth: 0)
        return (rows, matchCount)
    }

    /// The first rows under `root` that match a search, in outline order and
    /// no more than `limit` of them. Stops as soon as it has enough. Rows in
    /// `excluding` are passed over with everything under them.
    public func firstMatches(
        root: UUID? = nil,
        matching search: OutlineSearch,
        limit: Int,
        excluding: Set<UUID> = []
    ) -> [UUID] {
        guard limit > 0, !search.isEmpty else { return [] }
        var found: [UUID] = []
        func walk(_ children: ContiguousArray<Int>) {
            for slot in children {
                if found.count >= limit { return }
                if !excluding.isEmpty, excluding.contains(ids[slot]) { continue }
                if search.matches(searchable[slot]) {
                    found.append(ids[slot])
                }
                if !below[slot].isEmpty {
                    walk(below[slot])
                }
            }
        }
        walk(slots(under: root))
        return found
    }

    /// Whether a row matches a search, by its text, its note or the two together.
    public func matches(_ id: UUID, _ search: OutlineSearch) -> Bool {
        slotOf[id].map { search.matches(searchable[$0]) } ?? false
    }

    /// How many rows under `root` match a search.
    public func matchCount(root: UUID? = nil, matching search: OutlineSearch) -> Int {
        var count = 0
        func walk(_ children: ContiguousArray<Int>) {
            for slot in children {
                if search.matches(searchable[slot]) {
                    count += 1
                }
                if !below[slot].isEmpty {
                    walk(below[slot])
                }
            }
        }
        walk(slots(under: root))
        return count
    }

    /// Calls `body` with the tags of each row under `root` that has any, in
    /// outline order.
    func forEachTaggedRow(under root: UUID?, _ body: ([OutlineTags.IndexedTag]) -> Void) {
        func walk(_ children: ContiguousArray<Int>) {
            for slot in children {
                if !searchable[slot].tags.isEmpty {
                    body(searchable[slot].tags)
                }
                if !below[slot].isEmpty {
                    walk(below[slot])
                }
            }
        }
        walk(slots(under: root))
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
        place(addSlot(for: node), under: parent, at: index)
        return node.id
    }

    /// Adds a copy of a node with a new id. Its children are not copied.
    mutating func insert(copying node: OutlineNode, parent: UUID?, at index: Int?) -> UUID {
        let copy = OutlineNode(
            text: node.text,
            note: node.note,
            kind: node.kind,
            isCollapsed: node.isCollapsed,
            completedAt: node.completedAt,
            dueDate: node.dueDate,
            createdAt: node.createdAt
        )
        place(addSlot(for: copy), under: parent, at: index)
        return copy.id
    }

    public mutating func setText(_ text: String, for id: UUID) {
        guard let slot = slotOf[id], records[slot].text != text else { return }
        records[slot].text = text
        searchable[slot] = SearchableText(text, note: records[slot].note)
        touch(slot)
    }

    public mutating func setNote(_ note: String, for id: UUID) {
        guard let slot = slotOf[id], records[slot].note != note else { return }
        records[slot].note = note
        searchable[slot] = SearchableText(records[slot].text, note: note)
        touch(slot)
    }

    public mutating func setKind(_ kind: OutlineNode.Kind, for id: UUID) {
        guard let slot = slotOf[id] else { return }
        records[slot].kind = kind
        touch(slot)
    }

    public mutating func setDueDate(_ date: Date?, for id: UUID) {
        guard let slot = slotOf[id], records[slot].dueDate != date else { return }
        records[slot].dueDate = date
        touch(slot)
    }

    public mutating func toggleCompleted(_ id: UUID, now: Date = Date()) {
        guard let slot = slotOf[id] else { return }
        records[slot].completedAt = records[slot].isCompleted ? nil : now
        touch(slot)
    }

    public mutating func toggleCollapsed(_ id: UUID) {
        guard let slot = slotOf[id], !below[slot].isEmpty else { return }
        records[slot].isCollapsed.toggle()
        touch(slot)
    }

    /// Moves a node to `index` among the children of `parent`. The index counts
    /// the siblings without the moved node. Refuses moves that would make a cycle.
    @discardableResult
    public mutating func move(_ id: UUID, toParent parent: UUID?, at index: Int? = nil) -> Bool {
        guard let slot = slotOf[id] else { return false }
        if let parent {
            guard slotOf[parent] != nil, parent != id, !isDescendant(parent, of: id) else { return false }
        }
        detach(slot)
        place(slot, under: parent, at: index)
        touch(slot)
        return true
    }

    /// Makes the node the last child of the sibling above it.
    @discardableResult
    public mutating func indent(_ id: UUID) -> Bool {
        guard let slot = slotOf[id] else { return false }
        let siblings = slots(under: records[slot].parentID)
        guard let index = siblings.firstIndex(of: slot), index > 0 else { return false }
        let newParent = siblings[index - 1]
        move(id, toParent: ids[newParent])
        records[newParent].isCollapsed = false
        return true
    }

    /// Makes the node the next sibling of its parent. It never leaves `root`.
    @discardableResult
    public mutating func outdent(_ id: UUID, root: UUID? = nil) -> Bool {
        guard let parentID = self[id]?.parentID, parentID != root, let parentSlot = slotOf[parentID] else {
            return false
        }
        let grandparent = records[parentSlot].parentID
        guard let parentIndex = slots(under: grandparent).firstIndex(of: parentSlot) else { return false }
        return move(id, toParent: grandparent, at: parentIndex + 1)
    }

    /// Turns a task back into a plain bullet and clears its completion.
    @discardableResult
    public mutating func makeBullet(_ id: UUID) -> Bool {
        guard let slot = slotOf[id], records[slot].kind == .task else { return false }
        records[slot].kind = .bullet
        records[slot].completedAt = nil
        touch(slot)
        return true
    }

    /// What Return does in an empty row with no children: a task becomes a
    /// bullet, and a nested bullet moves out one level. Returns `false` when
    /// neither applies, so the caller splits the row as usual.
    @discardableResult
    public mutating func exitEmptyRow(_ id: UUID, root: UUID? = nil) -> Bool {
        guard let node = self[id], node.text.isEmpty, !hasChildren(id) else { return false }
        return makeBullet(id) || outdent(id, root: root)
    }

    @discardableResult
    public mutating func moveUp(_ id: UUID) -> Bool {
        guard let slot = slotOf[id] else { return false }
        let parent = records[slot].parentID
        guard let index = slots(under: parent).firstIndex(of: slot), index > 0 else { return false }
        return move(id, toParent: parent, at: index - 1)
    }

    @discardableResult
    public mutating func moveDown(_ id: UUID) -> Bool {
        guard let slot = slotOf[id] else { return false }
        let parent = records[slot].parentID
        let siblings = slots(under: parent)
        guard let index = siblings.firstIndex(of: slot), index < siblings.count - 1 else { return false }
        return move(id, toParent: parent, at: index + 1)
    }

    /// Splits a node at the caret, as Return does. Returns the node the caret
    /// should land in, at offset zero.
    public mutating func split(_ id: UUID, atUTF16Offset offset: Int) -> UUID {
        guard let slot = slotOf[id] else { return id }
        let node = records[slot]
        let text = node.text
        let clamped = min(max(offset, 0), text.utf16.count)
        let siblingIndex = slots(under: node.parentID).firstIndex(of: slot) ?? 0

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
    /// of a row does. Its note goes below the note of that row. Returns the row
    /// that received the text and the caret offset.
    public mutating func mergeWithPrevious(_ id: UUID, root: UUID? = nil) -> (id: UUID, utf16Offset: Int)? {
        guard let node = self[id], !hasChildren(id) else { return nil }
        let rows = visibleRows(root: root)
        guard let index = rows.firstIndex(where: { $0.id == id }), index > 0 else { return nil }
        let targetID = rows[index - 1].id
        guard let target = self[targetID] else { return nil }
        setText(target.text + node.text, for: targetID)
        if node.hasNote {
            setNote(target.hasNote ? target.note + "\n" + node.note : node.note, for: targetID)
        }
        delete(id)
        return (targetID, target.text.utf16.count)
    }

    /// Puts another outline in place of this one, as one change.
    public mutating func replace(with other: Outline) {
        let next = revision + 1
        self = other
        revision = next
    }

    /// Removes a node and everything under it.
    public mutating func delete(_ id: UUID) {
        guard let slot = slotOf[id] else { return }
        detach(slot)
        free(slot)
        revision += 1
    }

    // MARK: Private

    /// The slots of the children of `parent`, or of the top level for `nil`.
    private func slots(under parent: UUID?) -> ContiguousArray<Int> {
        guard let parent else { return top }
        return slotOf[parent].map { below[$0] } ?? []
    }

    /// Gives a node a slot. It is in no list of children until it is placed.
    @discardableResult
    private mutating func addSlot(for node: OutlineNode) -> Int {
        let text = SearchableText(node.text, note: node.note)
        if let slot = freeSlots.popLast() {
            ids[slot] = node.id
            records[slot] = node
            searchable[slot] = text
            slotOf[node.id] = slot
            return slot
        }
        ids.append(node.id)
        records.append(node)
        below.append([])
        searchable.append(text)
        slotOf[node.id] = ids.count - 1
        return ids.count - 1
    }

    /// Gives back the slots of a node and of everything under it. The node
    /// must already be out of its parent's list.
    private mutating func free(_ slot: Int) {
        for child in below[slot] {
            free(child)
        }
        below[slot] = []
        slotOf[ids[slot]] = nil
        // Let go of the text now, not when the slot is next used.
        records[slot].text = ""
        records[slot].note = ""
        searchable[slot] = SearchableText("", note: "")
        freeSlots.append(slot)
    }

    private mutating func touch(_ slot: Int) {
        records[slot].modifiedAt = Date()
        revision += 1
    }

    private mutating func detach(_ slot: Int) {
        if let parent = records[slot].parentID, let parentSlot = slotOf[parent] {
            below[parentSlot].removeAll { $0 == slot }
        } else {
            top.removeAll { $0 == slot }
        }
        revision += 1
    }

    private mutating func place(_ slot: Int, under wanted: UUID?, at index: Int?) {
        // A parent that does not exist would hide the node, so it goes to the
        // top level.
        let parentSlot = wanted.flatMap { slotOf[$0] }
        let siblings = parentSlot.map { below[$0] } ?? top
        let position = min(max(index ?? siblings.count, 0), siblings.count)
        let lower = position > 0 ? records[siblings[position - 1]].sortKey : nil
        let upper = position < siblings.count ? records[siblings[position]].sortKey : nil
        if let parentSlot {
            below[parentSlot].insert(slot, at: position)
        } else {
            top.insert(slot, at: position)
        }
        records[slot].parentID = parentSlot.map { ids[$0] }
        records[slot].sortKey = FractionalIndex.key(between: lower, and: upper)
        revision += 1
    }
}
