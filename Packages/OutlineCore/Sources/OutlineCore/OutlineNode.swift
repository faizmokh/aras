import Foundation

/// One bullet in the outline. This is also the shape of the record that will sync.
public struct OutlineNode: Identifiable, Hashable, Codable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case bullet
        case task
    }

    public let id: UUID
    public var parentID: UUID?
    /// Fractional index that orders the node among its siblings.
    public var sortKey: String
    /// Markdown source of the bullet's text.
    public var text: String
    /// Details that do not belong in the text. Markdown too, but on any number of lines.
    public var note: String
    public var kind: Kind
    public var isCollapsed: Bool
    public var completedAt: Date?
    public var dueDate: Date?
    public var createdAt: Date
    public var modifiedAt: Date

    public var isCompleted: Bool { completedAt != nil }
    /// Whether there is anything to read in the note. Blank lines are nothing.
    public var hasNote: Bool { !note.isEmpty && note.contains { !$0.isWhitespace } }

    public init(
        id: UUID = UUID(),
        parentID: UUID? = nil,
        sortKey: String = "",
        text: String = "",
        note: String = "",
        kind: Kind = .bullet,
        isCollapsed: Bool = false,
        completedAt: Date? = nil,
        dueDate: Date? = nil,
        createdAt: Date = Date(),
        modifiedAt: Date = Date()
    ) {
        self.id = id
        self.parentID = parentID
        self.sortKey = sortKey
        self.text = text
        self.note = note
        self.kind = kind
        self.isCollapsed = isCollapsed
        self.completedAt = completedAt
        self.dueDate = dueDate
        self.createdAt = createdAt
        self.modifiedAt = modifiedAt
    }
}
