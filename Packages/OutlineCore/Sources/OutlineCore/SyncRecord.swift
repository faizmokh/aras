import CryptoKit
import Foundation

/// A node as the server keeps it.
///
/// A deleted node stays as a record with `deletedAt` set and its content in
/// place, so a device that edited it meanwhile can bring it back.
public struct SyncRecord: Hashable, Sendable {
    /// Whether the node is collapsed belongs to each device and is always `false` here.
    public private(set) var node: OutlineNode
    public var deletedAt: Date?

    public var id: UUID { node.id }
    public var isDeleted: Bool { deletedAt != nil }

    public init(node: OutlineNode, deletedAt: Date? = nil) {
        self.node = node
        self.node.isCollapsed = false
        self.deletedAt = deletedAt
    }
}

extension OutlineNode {
    /// Whether two versions of a node agree on what is synced. The date of
    /// the last change alone is not worth an upload.
    func isSynced(with other: OutlineNode) -> Bool {
        sortKey == other.sortKey && hasSameContent(as: other)
    }

    /// The same, but blind to a new place among the same siblings. Reordering
    /// a node does not bring it back once another device has deleted it.
    func hasSameContent(as other: OutlineNode) -> Bool {
        parentID == other.parentID && text == other.text && note == other.note && kind == other.kind
            && completedAt == other.completedAt && dueDate == other.dueDate
    }
}

/// One node changed on this device and on the server since they last agreed.
struct NodeMerge {
    var node: OutlineNode
    /// What this device wrote, where it could not be merged into `node`.
    var leftover: (text: String, note: String)?

    /// `base` is the version both sides started from, or `nil` if there is
    /// none. If `serverWins`, whatever collides is settled for the server and
    /// nothing is left over.
    init(base: OutlineNode?, local: OutlineNode, server: OutlineNode, serverWins: Bool = false) {
        let localIsLater = !serverWins && local.modifiedAt > server.modifiedAt

        func pick<Value: Equatable>(_ value: (OutlineNode) -> Value) -> Value {
            let ours = value(local)
            let theirs = value(server)
            if let base {
                let before = value(base)
                if ours == before { return theirs }
                if theirs == before { return ours }
            }
            return localIsLater ? ours : theirs
        }

        /// The merged text, and this device's version if it had to give way.
        func merge(_ value: (OutlineNode) -> String) -> (merged: String, leftover: String?) {
            let ours = value(local)
            let theirs = value(server)
            if ours == theirs { return (theirs, nil) }
            if let base, let merged = TextMerge.merge(base: value(base), local: ours, server: theirs) {
                return (merged, nil)
            }
            if serverWins { return (theirs, nil) }
            // Writing something outlasts clearing it.
            if ours.isEmpty { return (theirs, nil) }
            if theirs.isEmpty { return (ours, nil) }
            return (theirs, ours)
        }

        // The parent and the sort key only mean something together.
        struct Place: Equatable {
            var parentID: UUID?
            var sortKey: String
        }
        let place = pick { Place(parentID: $0.parentID, sortKey: $0.sortKey) }
        let text = merge(\.text)
        let note = merge(\.note)

        node = server
        node.isCollapsed = local.isCollapsed
        node.parentID = place.parentID
        node.sortKey = place.sortKey
        node.text = text.merged
        node.note = note.merged
        node.kind = pick(\.kind)
        node.completedAt = pick(\.completedAt)
        node.dueDate = pick(\.dueDate)
        node.modifiedAt = max(local.modifiedAt, server.modifiedAt)
        if text.leftover != nil || note.leftover != nil {
            leftover = (text.leftover ?? text.merged, note.leftover ?? "")
        }
    }

    /// An id for the copy that holds `leftover`. It follows from the content,
    /// so settling the same conflict again does not make a second copy.
    static func copyID(of id: UUID, text: String, note: String, attempt: Int) -> UUID {
        var hash = SHA256()
        for part in [id.uuidString, String(attempt), String(text.utf8.count), text, note] {
            hash.update(data: Data(part.utf8))
            hash.update(data: [0])
        }
        var bytes = Array(hash.finalize().prefix(16))
        bytes[6] = bytes[6] & 0x0F | 0x80
        bytes[8] = bytes[8] & 0x3F | 0x80
        return bytes.withUnsafeBytes { UUID(uuid: $0.loadUnaligned(as: uuid_t.self)) }
    }
}
