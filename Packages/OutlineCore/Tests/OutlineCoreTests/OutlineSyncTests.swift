import Foundation
import Testing
@testable import OutlineCore

private struct Generator: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

/// A server that, like CloudKit, takes a record only from a device that has
/// seen the version it replaces, and hands out what changed since a point.
private final class Server {
    var records: [UUID: (record: SyncRecord, version: Int)] = [:]
    var log: [UUID] = []

    func save(_ record: SyncRecord, replacing version: Int?) -> Bool {
        guard records[record.id]?.version == version else { return false }
        log.append(record.id)
        records[record.id] = (record, log.count)
        return true
    }
}

private struct Mac {
    var outline = Outline()
    var sync = OutlineSyncState()
    var versions: [UUID: Int] = [:]
    var fetched = 0
    let server: Server

    init(_ server: Server) { self.server = server }

    /// Fetches up to `limit` changes, so a fetch can stop halfway.
    @discardableResult
    mutating func fetch(limit: Int = .max) -> OutlineMergeResult {
        let end = min(server.log.count, fetched + min(limit, server.log.count))
        var seen = Set<UUID>()
        var incoming: [SyncRecord] = []
        for id in server.log[fetched..<end] where seen.insert(id).inserted {
            let entry = server.records[id]!
            if versions[id] == entry.version { continue }
            versions[id] = entry.version
            incoming.append(entry.record)
        }
        fetched = end
        return sync.merge(incoming, into: &outline)
    }

    /// Sends up to `limit` changes, settling any the server refuses.
    @discardableResult
    mutating func send(limit: Int = .max) -> OutlineMergeResult {
        var refused: [SyncRecord] = []
        for record in sync.pendingChanges(in: outline).prefix(limit) {
            if server.save(record, replacing: versions[record.id]) {
                versions[record.id] = server.records[record.id]!.version
                sync.didSave([record])
            } else {
                let entry = server.records[record.id]!
                versions[record.id] = entry.version
                refused.append(entry.record)
            }
        }
        return sync.merge(refused, into: &outline)
    }
}

/// Syncs until there is nothing left to say. Fails if the devices never agree.
private func settle(_ macs: inout [Mac], _ comment: String = "") {
    for _ in 0..<40 {
        for index in macs.indices {
            macs[index].fetch()
            macs[index].send()
        }
        if macs.allSatisfy({ $0.fetched == $0.server.log.count && $0.sync.pendingChanges(in: $0.outline).isEmpty }) {
            return
        }
    }
    Issue.record("never settled \(comment)")
}

private func lines(_ outline: Outline) -> [String] {
    var result: [String] = []
    func walk(_ parent: UUID?, _ depth: Int) {
        for node in outline.children(of: parent) {
            let mark = node.isCompleted ? "x" : node.kind == .task ? "-" : ""
            result.append("\(depth)\(mark):\(node.text)" + (node.note.isEmpty ? "" : "|\(node.note)"))
            walk(node.id, depth + 1)
        }
    }
    walk(nil, 0)
    return result
}

private func pair(_ build: (inout Outline) -> Void) -> [Mac] {
    let server = Server()
    var macs = [Mac(server), Mac(server)]
    build(&macs[0].outline)
    settle(&macs)
    return macs
}

@Suite struct TextMergeTests {
    @Test func keepsEditsToDifferentWords() {
        #expect(TextMerge.merge(base: "buy milk and eggs", local: "buy oat milk and eggs", server: "buy milk and six eggs")
            == "buy oat milk and six eggs")
        #expect(TextMerge.merge(base: "a\nb\nc", local: "A\nb\nc", server: "a\nb\nC\nd") == "A\nb\nC\nd")
        #expect(TextMerge.merge(base: "👩‍👩‍👧 x é", local: "👩‍👩‍👧 y é", server: "👨‍👩‍👦 x é") == "👨‍👩‍👦 y é")
    }

    @Test func takesTheSideThatChanged() {
        #expect(TextMerge.merge(base: "a", local: "b", server: "a") == "b")
        #expect(TextMerge.merge(base: "a", local: "a", server: "b") == "b")
        #expect(TextMerge.merge(base: "a", local: "b", server: "b") == "b")
        #expect(TextMerge.merge(base: "a b c", local: "x b c", server: "x b y") == "x b y")
    }

    @Test func refusesEditsThatCollide() {
        #expect(TextMerge.merge(base: "call Sam", local: "call Ana", server: "call Bo") == nil)
        #expect(TextMerge.merge(base: "note", local: "note one", server: "note two") == nil)
        #expect(TextMerge.merge(base: "", local: "one", server: "two") == nil)
        #expect(TextMerge.merge(base: "one two three", local: "uno dos tres", server: "one deux three") == nil)
    }
}

@Suite struct OutlineSyncTests {
    @Test func changesToDifferentFieldsAreBothKept() {
        var macs = pair { $0.insert(text: "a", kind: .task) }
        let id = macs[0].outline.allNodes[0].id
        macs[0].outline.setText("b", for: id)
        macs[0].outline.toggleCollapsed(id)
        macs[1].outline.toggleCompleted(id)
        macs[1].outline.setNote("n", for: id)
        settle(&macs)
        #expect(lines(macs[0].outline) == ["0x:b|n"])
        #expect(lines(macs[1].outline) == ["0x:b|n"])
    }

    @Test func collidingTextIsKeptInARowBelow() {
        var macs = pair {
            let id = $0.insert(text: "call Sam")
            $0.insert(text: "child", parent: id)
            $0.insert(text: "end")
        }
        let id = macs[0].outline.children(of: nil)[0].id
        macs[0].outline.setText("call Ana", for: id)
        macs[1].outline.setText("call Bo", for: id)
        settle(&macs)
        #expect(lines(macs[0].outline) == ["0:call Ana", "1:child", "0:call Bo", "0:end"])
        #expect(lines(macs[1].outline) == lines(macs[0].outline))
    }

    @Test func settlingTheSameConflictTwiceMakesOneCopy() {
        var macs = pair { $0.insert(text: "a") }
        let id = macs[0].outline.allNodes[0].id
        macs[1].outline.setText("c", for: id)
        var once = macs[1]
        var again = macs[1]
        var node = macs[0].outline[id]!
        node.text = "b"
        let first = once.sync.merge([SyncRecord(node: node)], into: &once.outline)
        let second = again.sync.merge([SyncRecord(node: node)], into: &again.outline)
        #expect(first.copies.count == 1)
        #expect(first.copies == second.copies)
    }

    @Test func deletingRemovesTheSubtreeEverywhere() {
        var macs = pair {
            let id = $0.insert(text: "a")
            $0.insert(text: "a1", parent: $0.insert(text: "b", parent: id))
            $0.insert(text: "c")
        }
        macs[1].outline.delete(macs[1].outline.children(of: nil)[0].id)
        settle(&macs)
        #expect(lines(macs[0].outline) == ["0:c"])
    }

    @Test(arguments: [0, 1]) func anEditOutlastsADeletion(editor: Int) {
        var macs = pair {
            let id = $0.insert(text: "a")
            $0.insert(text: "a1", parent: id)
            $0.insert(text: "a2", parent: id)
        }
        let top = macs[0].outline.children(of: nil)[0].id
        let child = macs[0].outline.children(of: top)[0].id
        macs[editor].outline.setText("edited", for: child)
        macs[1 - editor].outline.delete(top)
        settle(&macs)
        #expect(lines(macs[0].outline) == ["0:a", "1:edited"])
        #expect(lines(macs[1].outline) == ["0:a", "1:edited"])
    }

    @Test(arguments: [0, 1]) func reorderingDoesNotUndoADeletion(mover: Int) {
        var macs = pair { for text in ["a", "b", "c"] { $0.insert(text: text) } }
        let id = macs[0].outline.children(of: nil)[2].id
        macs[mover].outline.moveUp(id)
        macs[1 - mover].outline.delete(id)
        settle(&macs)
        #expect(lines(macs[0].outline) == ["0:a", "0:b"])
        #expect(lines(macs[1].outline) == ["0:a", "0:b"])
    }

    @Test(arguments: [0, 1]) func aNewChildBringsBackItsParent(author: Int) {
        var macs = pair { $0.insert(text: "a1", parent: $0.insert(text: "a")) }
        let top = macs[0].outline.children(of: nil)[0].id
        macs[author].outline.insert(text: "new", parent: top)
        macs[1 - author].outline.delete(top)
        settle(&macs)
        #expect(lines(macs[0].outline) == ["0:a", "1:new"])
        #expect(lines(macs[1].outline) == ["0:a", "1:new"])
    }

    @Test func movesThatMakeALoopAreUntangled() {
        var macs = pair { for text in ["a", "b", "c"] { $0.insert(text: text) } }
        let ids = macs[0].outline.children(of: nil).map(\.id)
        macs[0].outline.move(ids[0], toParent: ids[1])
        macs[1].outline.move(ids[1], toParent: ids[0])
        settle(&macs)
        #expect(macs[0].outline.visibleRows().count == 3)
        #expect(lines(macs[0].outline) == lines(macs[1].outline))
    }

    @Test func rowsAddedInTheSamePlaceStayTogether() {
        var macs = pair { for text in ["start", "end"] { $0.insert(text: text) } }
        for (index, name) in ["a", "b"].enumerated() {
            for number in 1...4 { macs[index].outline.insert(text: "\(name)\(number)", at: number) }
        }
        settle(&macs)
        #expect(lines(macs[0].outline) == ["start", "a1", "a2", "a3", "a4", "b1", "b2", "b3", "b4", "end"].map { "0:" + $0 })
        #expect(lines(macs[1].outline) == lines(macs[0].outline))
    }

    @Test func aFirstSyncKeepsBothOutlines() {
        let server = Server()
        var macs = [Mac(server), Mac(server)]
        for (index, name) in ["a", "b"].enumerated() {
            for number in 1...3 {
                let id = macs[index].outline.insert(text: "\(name)\(number)")
                macs[index].outline.insert(text: "child", parent: id)
            }
        }
        settle(&macs)
        #expect(macs[0].outline.children(of: nil).map(\.text) == ["a1", "a2", "a3", "b1", "b2", "b3"])
        #expect(lines(macs[1].outline) == lines(macs[0].outline))
        #expect(macs[1].outline.count == 12)
    }

    @Test func aChildThatArrivesFirstIsShownAndThenPlaced() {
        var outline = Outline()
        var sync = OutlineSyncState()
        let parent = OutlineNode(sortKey: "V", text: "parent")
        let child = OutlineNode(parentID: parent.id, sortKey: "V", text: "child")
        sync.merge([SyncRecord(node: child)], into: &outline)
        #expect(lines(outline) == ["0:child"])
        #expect(sync.pendingChanges(in: outline).isEmpty)
        sync.merge([SyncRecord(node: parent)], into: &outline)
        #expect(lines(outline) == ["0:parent", "1:child"])
        #expect(sync.pendingChanges(in: outline).isEmpty)
    }

    @Test func insertingBetweenEqualSortKeysKeepsTheOrder() {
        let nodes = ["a", "b", "c"].map { OutlineNode(sortKey: "V", text: $0) } + [OutlineNode(sortKey: "W", text: "d")]
        var outline = Outline(nodes: nodes)
        outline.insert(text: "new", at: 1)
        #expect(outline.children(of: nil)[1].text == "new")
        #expect(lines(Outline(nodes: outline.allNodes)) == lines(outline))
    }

    /// Devices edit, fetch and send at random, often only in part. They must
    /// end with the same outline, and with a tree that has no loops.
    @Test(arguments: 1...150) func devicesAlwaysAgree(seed: UInt64) {
        var random = Generator(state: seed)
        let server = Server()
        var macs = (0..<(seed % 3 == 0 ? 3 : 2)).map { _ in Mac(server) }
        for number in 0..<5 { macs[0].outline.insert(text: "row \(number) of five") }
        settle(&macs)

        for step in 0..<250 {
            let index = macs.indices.randomElement(using: &random)!
            // Dictionary order differs from run to run, so pick from a sorted list.
            let nodes = macs[index].outline.allNodes.sorted { ($0.text, $0.sortKey) < ($1.text, $1.sortKey) }
            let node = nodes.randomElement(using: &random)
            let other = nodes.randomElement(using: &random)
            let place = Int.random(in: 0..<4, using: &random)
            switch Int.random(in: 0..<16, using: &random) {
            case 0, 1: macs[index].outline.insert(text: "new \(step)", parent: node?.id, at: place)
            case 2: macs[index].outline.insert(text: "top \(step)")
            case 3, 4: if let node { macs[index].outline.setText(node.text + " \(step)", for: node.id) }
            case 5: if let node { macs[index].outline.setText("\(step) " + node.text, for: node.id) }
            case 6: if let node { macs[index].outline.setNote("note \(step)", for: node.id) }
            case 7, 8, 9:
                if let node, let other { macs[index].outline.move(node.id, toParent: other.id, at: place) }
            case 10: if let node { macs[index].outline.outdent(node.id) }
            case 11: if let node { macs[index].outline.toggleCompleted(node.id) }
            case 12: if let node, nodes.count > 5 { macs[index].outline.delete(node.id) }
            case 13: macs[index].fetch(limit: Int.random(in: 1...6, using: &random))
            case 14: macs[index].send(limit: Int.random(in: 1...6, using: &random))
            default:
                macs[index].fetch()
                macs[index].send()
            }
        }
        settle(&macs, "seed \(seed)")

        for mac in macs {
            #expect(lines(mac.outline) == lines(macs[0].outline), "seed \(seed)")
            #expect(lines(mac.outline).count == mac.outline.count, "seed \(seed): unreachable rows")
            #expect(lines(Outline(nodes: mac.outline.allNodes)) == lines(mac.outline), "seed \(seed): order")
            #expect(mac.outline.count == server.records.values.filter { !$0.record.isDeleted }.count, "seed \(seed)")
        }
    }

    /// Without deletions, every word typed on any device is still there.
    @Test(arguments: 1...60) func noWordIsLost(seed: UInt64) {
        var random = Generator(state: seed)
        var macs = pair { for number in 0..<4 { $0.insert(text: "row\(number)") } }
        var words = Set<String>()
        for step in 0..<120 {
            let index = macs.indices.randomElement(using: &random)!
            let nodes = macs[index].outline.allNodes.sorted { ($0.text, $0.note) < ($1.text, $1.note) }
            let node = nodes.randomElement(using: &random)!
            let word = "w\(step)w"
            switch Int.random(in: 0..<6, using: &random) {
            case 0, 1:
                macs[index].outline.setText(node.text + " " + word, for: node.id)
                words.insert(word)
            case 2:
                macs[index].outline.setNote(word + "\n" + node.note, for: node.id)
                words.insert(word)
            case 3: macs[index].outline.move(node.id, toParent: nodes.randomElement(using: &random)!.id)
            case 4: macs[index].fetch()
            default: macs[index].send(limit: 3)
            }
        }
        settle(&macs)
        let kept = Set(lines(macs[1].outline).joined(separator: " ").split { !$0.isLetter && !$0.isNumber }.map(String.init))
        #expect(words.subtracting(kept).isEmpty, "seed \(seed)")
        #expect(lines(macs[0].outline) == lines(macs[1].outline))
    }
}

/// Timings on a large outline. Run with:
/// `SYNC_TIMINGS=1 swift test -c release -Xswiftc -enable-testing --filter OutlineSyncTimings`
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["SYNC_TIMINGS"] != nil))
struct OutlineSyncTimings {
    private func time<T>(_ name: String, _ body: () -> T) -> T {
        var result: T?
        let duration = ContinuousClock().measure { result = body() }
        print("TIMING \(name): \(duration.formatted(.units(allowed: [.milliseconds], fractionalPart: .show(length: 2))))")
        return result!
    }

    @Test(arguments: ["nested", "flat", "deep"]) func largeOutline(shape: String) {
        let count = 100_000
        let keys = FractionalIndex.keys(count, between: nil, and: nil)
        var nodes: [OutlineNode] = []
        for index in 0..<count {
            let parent: UUID? = switch shape {
            case "flat": nil
            case "deep": index % 1_000 == 0 ? nil : nodes[index - 1].id
            default: index < 100 ? nil : nodes[index / 10].id
            }
            nodes.append(OutlineNode(parentID: parent, sortKey: keys[index], text: "Row number \(index) with some words"))
        }
        let records = nodes.map { SyncRecord(node: $0) }
        var outline = Outline()
        var sync = OutlineSyncState()
        _ = time("\(shape) load outline for comparison") { Outline(nodes: nodes) }
        time("\(shape) first download of 100k") { _ = sync.merge(records, into: &outline) }
        #expect(outline.count == count)
        #expect(time("\(shape) find changes, none") { sync.pendingChanges(in: outline) }.isEmpty)
        outline.setText("changed", for: nodes[500].id)
        #expect(time("\(shape) find changes, one") { sync.pendingChanges(in: outline) }.count == 1)

        func edited(_ range: Range<Int>, _ text: String) -> [SyncRecord] {
            range.map { index in
                var node = nodes[index]
                node.text = text + " \(index)"
                return SyncRecord(node: node)
            }
        }
        time("\(shape) receive one") { _ = sync.merge(edited(700..<701, "x"), into: &outline) }
        // As in the app, where undo holds a copy of the outline.
        let undo = outline
        time("\(shape) receive one, copy held") { _ = sync.merge(edited(701..<702, "x"), into: &outline) }
        time("\(shape) receive 400") { _ = sync.merge(edited(1_000..<1_400, "x"), into: &outline) }
        for index in 2_000..<2_400 { outline.setText("mine \(index)", for: nodes[index].id) }
        time("\(shape) receive 400 conflicts") { _ = sync.merge(edited(2_000..<2_400, "theirs"), into: &outline) }
        let new = SyncRecord(node: OutlineNode(parentID: nodes[5].parentID, sortKey: nodes[5].sortKey + "V", text: "new"))
        time("\(shape) receive a new row") { _ = sync.merge([new], into: &outline) }
        time("\(shape) receive 50k deletions") {
            _ = sync.merge(records[50_000...].map { SyncRecord(node: $0.node, deletedAt: .now) }, into: &outline)
        }
        #expect(undo.count == count)

        var history = RemoteHistory()
        let copy = outline
        history.record(sync.merge(edited(3_000..<3_400, "y"), into: &outline))
        var restored = time("\(shape) undo over 400 remote edits") { history.updated(copy, from: 0, current: outline) }
        time("\(shape) date what undo changed") { restored.markChanges(since: outline) }

        let folder = FileManager.default.temporaryDirectory.appending(path: "aras-timing-\(UUID().uuidString)")
        try! FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        var storage = OutlineStorage(outlineURL: folder.appending(path: "outline.json"))
        time("\(shape) save outline only") { try! storage.save(undo, sync: nil) }
        time("\(shape) save both") { try! storage.save(undo, sync: sync) }
        _ = time("\(shape) load both") { try! storage.load() }
    }
}

/// An outline with undo as the app has it: whole copies, each with a mark.
private struct Editor {
    var mac: Mac
    var history = RemoteHistory()
    var undoStack: [(outline: Outline, mark: Int)] = []
    var redoStack: [(outline: Outline, mark: Int)] = []

    mutating func edit(_ change: (inout Outline) -> Void) {
        undoStack.append((mac.outline, history.mark))
        redoStack = []
        change(&mac.outline)
    }

    mutating func undo() {
        guard let step = undoStack.popLast() else { return }
        redoStack.append((mac.outline, history.mark))
        restore(step)
    }

    mutating func redo() {
        guard let step = redoStack.popLast() else { return }
        undoStack.append((mac.outline, history.mark))
        restore(step)
    }

    private mutating func restore(_ step: (outline: Outline, mark: Int)) {
        var outline = history.updated(step.outline, from: step.mark, current: mac.outline)
        outline.markChanges(since: mac.outline)
        mac.outline = outline
    }

    /// Sends and fetches, noting what came in.
    mutating func sync(with other: inout Mac) {
        for _ in 0..<4 {
            other.fetch()
            other.send()
            history.record(mac.fetch())
            history.record(mac.send())
        }
    }
}

@Suite struct RemoteUndoTests {
    private func start(_ build: (inout Outline) -> Void) -> (Editor, Mac) {
        let macs = pair(build)
        return (Editor(mac: macs[0]), macs[1])
    }

    @Test func undoKeepsWhatCameInSince() {
        var (editor, other) = start { for text in ["a", "b", "c"] { $0.insert(text: text) } }
        let ids = editor.mac.outline.children(of: nil).map(\.id)
        editor.edit { $0.setText("a mine", for: ids[0]) }
        other.outline.setText("b theirs", for: ids[1])
        other.outline.delete(ids[2])
        other.outline.insert(text: "d")
        editor.sync(with: &other)
        editor.undo()
        #expect(lines(editor.mac.outline) == ["0:a", "0:b theirs", "0:d"])
        editor.sync(with: &other)
        #expect(lines(other.outline) == ["0:a", "0:b theirs", "0:d"])
        editor.redo()
        #expect(lines(editor.mac.outline) == ["0:a mine", "0:b theirs", "0:d"])
    }

    @Test func undoingTypingKeepsWordsAddedElsewhereInTheRow() {
        var (editor, other) = start { $0.insert(text: "buy milk and eggs") }
        let id = editor.mac.outline.allNodes[0].id
        editor.edit { $0.setText("buy oat milk and eggs", for: id) }
        other.outline.setText("buy milk and six eggs", for: id)
        editor.sync(with: &other)
        #expect(editor.mac.outline[id]?.text == "buy oat milk and six eggs")
        editor.undo()
        #expect(editor.mac.outline[id]?.text == "buy milk and six eggs")
    }

    @Test func undoingADeletionBringsBackTheRows() {
        var (editor, other) = start { $0.insert(text: "a1", parent: $0.insert(text: "a")) }
        let id = editor.mac.outline.children(of: nil)[0].id
        editor.edit { $0.delete(id) }
        other.outline.insert(text: "z")
        editor.sync(with: &other)
        #expect(lines(other.outline) == ["0:z"])
        editor.undo()
        editor.sync(with: &other)
        #expect(lines(editor.mac.outline) == ["0:a", "1:a1", "0:z"])
        #expect(lines(other.outline) == ["0:a", "1:a1", "0:z"])
    }

    @Test func undoingANewRowKeepsItIfAnotherMacAddedToIt() {
        var (editor, other) = start { $0.insert(text: "a") }
        editor.edit { $0.insert(text: "mine") }
        editor.sync(with: &other)
        other.outline.insert(text: "theirs", parent: other.outline.children(of: nil)[1].id)
        editor.sync(with: &other)
        editor.undo()
        #expect(lines(editor.mac.outline) == ["0:a", "0:mine", "1:theirs"])
    }

    @Test func anUndoCountsAsTheLatestChange() {
        var (editor, other) = start { $0.insert(text: "a") }
        let id = editor.mac.outline.allNodes[0].id
        let first = Date(timeIntervalSinceReferenceDate: 1)
        editor.edit { $0.setDueDate(first, for: id) }
        editor.sync(with: &other)
        other.outline.setDueDate(first + 1, for: id)
        editor.undo()
        editor.sync(with: &other)
        #expect(editor.mac.outline[id]?.dueDate == nil)
        #expect(other.outline[id]?.dueDate == nil)
    }

    /// Nothing the other Mac wrote is lost to undo and redo here, whatever the order.
    @Test(arguments: 1...80) func undoNeverLosesRemoteWords(seed: UInt64) {
        var random = Generator(state: seed)
        var (editor, other) = start { for number in 0..<4 { $0.insert(text: "row\(number)") } }
        var words = Set<String>()
        for step in 0..<120 {
            func pick(_ outline: Outline) -> OutlineNode {
                outline.allNodes.sorted { ($0.text, $0.note) < ($1.text, $1.note) }.randomElement(using: &random)!
            }
            let mine = pick(editor.mac.outline)
            let target = pick(editor.mac.outline)
            let theirs = pick(other.outline)
            switch Int.random(in: 0..<11, using: &random) {
            case 0: editor.edit { $0.setText($0[mine.id]!.text + " m\(step)", for: mine.id) }
            case 1: editor.edit { $0.insert(text: "m\(step)", parent: mine.id) }
            case 2: editor.edit { $0.move(mine.id, toParent: target.id) }
            case 3: editor.edit { $0.setNote("m\(step)\n" + mine.note, for: mine.id) }
            case 4, 5: editor.undo()
            case 6: editor.redo()
            case 7:
                other.outline.setText("t\(step)t " + theirs.text, for: theirs.id)
                words.insert("t\(step)t")
            case 8:
                other.outline.insert(text: "t\(step)t", parent: theirs.id)
                words.insert("t\(step)t")
            case 9: other.outline.move(theirs.id, toParent: pick(other.outline).id)
            default: editor.sync(with: &other)
            }
            #expect(lines(editor.mac.outline).count == editor.mac.outline.count, "seed \(seed) step \(step)")
        }
        while !editor.undoStack.isEmpty { editor.undo() }
        editor.sync(with: &other)
        var macs = [editor.mac, other]
        settle(&macs, "seed \(seed)")
        #expect(lines(macs[0].outline) == lines(macs[1].outline), "seed \(seed)")
        let kept = Set(lines(macs[1].outline).joined(separator: " ").split { !$0.isLetter && !$0.isNumber }.map(String.init))
        #expect(words.subtracting(kept).isEmpty, "seed \(seed) \(words.subtracting(kept))")
    }
}

@Suite struct OutlineStorageFilesTests {
    /// A folder of its own for each test, removed afterwards.
    private func withStorage(_ body: (OutlineStorage) throws -> Void) throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "aras-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try body(OutlineStorage(outlineURL: folder.appending(path: "outline.json")))
    }

    private func sample() -> (Outline, OutlineSyncState) {
        var macs = pair { for text in ["a", "b \"q\"\nü", "c"] { $0.insert(text: text) } }
        macs[1].outline.delete(macs[1].outline.children(of: nil)[2].id)
        settle(&macs)
        macs[0].outline.insert(text: "unsent")
        let lost = OutlineNode(parentID: UUID(), sortKey: "V", text: "child of nobody")
        var sync = macs[0].sync
        sync.merge([SyncRecord(node: lost)], into: &macs[0].outline)
        return (macs[0].outline, sync)
    }

    @Test func bothComeBackAsTheyWere() throws {
        try withStorage { storage in
            var storage = storage
            let (outline, sync) = sample()
            try storage.save(outline, sync: sync)
            var reopened = OutlineStorage(outlineURL: storage.outlineURL)
            let saved = try reopened.load()
            #expect(saved.outline == outline)
            #expect(saved.sync == sync)
            #expect(saved.sync?.pendingChanges(in: saved.outline).map(\.node.text) == ["unsent"])
            #expect(try FileManager.default.contentsOfDirectory(atPath: storage.outlineURL.deletingLastPathComponent().path).count == 2)
        }
    }

    @Test func anOutlineSavedAloneStillGoesWithTheSyncState() throws {
        try withStorage { storage in
            var storage = storage
            var (outline, sync) = sample()
            try storage.save(outline, sync: sync)
            outline.insert(text: "later")
            try storage.save(outline, sync: nil)
            var reopened = OutlineStorage(outlineURL: storage.outlineURL)
            #expect(try reopened.load().sync == sync)
        }
    }

    @Test func theAccountAndPositionAreKept() throws {
        try withStorage { storage in
            var storage = storage
            var outline = Outline()
            outline.insert(text: "a")
            var sync = OutlineSyncState(account: "me")
            sync.position = Data([1, 2, 3])
            #expect(sync.isEmpty)
            try storage.save(outline, sync: sync)
            var reopened = OutlineStorage(outlineURL: storage.outlineURL)
            let saved = try reopened.load().sync
            #expect(saved == sync)
            #expect(saved?.account == "me")
            #expect(saved?.position == Data([1, 2, 3]))
        }
    }

    @Test func eachServerHasItsOwnSyncState() throws {
        try withStorage { storage in
            let (outline, sync) = sample()
            var development = OutlineStorage(outlineURL: storage.outlineURL, server: "development")
            var production = OutlineStorage(outlineURL: storage.outlineURL)
            #expect(development.syncURL != production.syncURL)
            try development.save(outline, sync: sync)
            let other = try production.load()
            #expect(other.outline == outline)
            #expect(other.sync == nil)
        }
    }

    @Test func readingAlikeIgnoresIdsOnly() {
        func make(_ last: String) -> (Outline, UUID) {
            var outline = Outline()
            let top = outline.insert(text: "top")
            outline.insert(text: last, parent: top)
            return (outline, top)
        }
        let (a, topA) = make("x")
        var (b, topB) = make("x")
        #expect(a.readsLike(b))
        #expect(!a.readsLike(make("y").0))
        b.insert(text: "more")
        #expect(!a.readsLike(b))
        #expect(a.readsLike(b, under: topA, topB))
        b.insert(text: "below", parent: topB)
        #expect(!a.readsLike(b, under: topA, topB))
    }

    @Test func anOlderOutlineDropsTheSyncStateForGood() throws {
        try withStorage { storage in
            var storage = storage
            let (outline, sync) = sample()
            let copy = storage.outlineURL.appendingPathExtension("old")
            try storage.save(Outline(), sync: nil)
            try FileManager.default.copyItem(at: storage.outlineURL, to: copy)
            try storage.save(outline, sync: sync)
            _ = try FileManager.default.replaceItemAt(storage.outlineURL, withItemAt: copy)
            #expect(FileManager.default.fileExists(atPath: storage.syncURL.path))

            for _ in 0..<3 {
                var reopened = OutlineStorage(outlineURL: storage.outlineURL)
                let saved = try reopened.load()
                #expect(saved.sync == nil)
                // Saving on must not make it look like a pair again.
                for _ in 0..<5 { try reopened.save(saved.outline, sync: nil) }
            }
        }
    }

    @Test func aFileWithNoStampOrADamagedStateIsAFreshStart() throws {
        try withStorage { storage in
            var storage = storage
            let (outline, sync) = sample()
            try storage.save(outline, sync: sync)
            // As an older version of the app would write it.
            try OutlineFile.data(for: outline).write(to: storage.outlineURL, options: .atomic)
            removexattr(storage.outlineURL.path, "com.faizmokh.aras.stamp", 0)
            var reopened = OutlineStorage(outlineURL: storage.outlineURL)
            let saved = try reopened.load()
            #expect(saved.outline == outline)
            #expect(saved.sync == nil)

            try reopened.save(outline, sync: sync)
            try Data("{}".utf8).write(to: storage.syncURL)
            var damaged = OutlineStorage(outlineURL: storage.outlineURL)
            #expect(try damaged.load().sync == nil)
        }
    }

    @Test func anUnreadableOutlineLeavesNothingToDelete() throws {
        try withStorage { storage in
            var storage = storage
            let (outline, sync) = sample()
            try storage.save(outline, sync: sync)
            try Data("nonsense".utf8).write(to: storage.outlineURL)
            var reopened = OutlineStorage(outlineURL: storage.outlineURL)
            #expect(throws: (any Error).self) { try reopened.load() }
            // The app starts afresh and saves. The old state must not return.
            try reopened.save(Outline(), sync: nil)
            var next = OutlineStorage(outlineURL: storage.outlineURL)
            #expect(try next.load().sync == nil)
        }
    }
}
