import Foundation
import OutlineCore

/// The guide to what Aras does. It is made of ordinary rows, so trying a
/// feature on the guide is how to learn it.
extension Outline {
    /// What a new user sees on first launch: an empty row, which gets the
    /// caret, and the guide under it.
    static func firstLaunch() -> (outline: Outline, guide: UUID) {
        var outline = Outline()
        outline.insert(text: "")
        let guide = outline.insertGuide()
        return (outline, guide)
    }

    /// Adds the guide at the end of the top level and returns its row.
    mutating func insertGuide() -> UUID {
        let guide = insert(text: "Aras guide")
        setNote("These are ordinary rows. Edit them, complete them or delete the lot.", for: guide)

        let write = insert(text: "Write", parent: guide)
        insert(text: "Press Return for a new row", parent: write)
        insert(text: "Press Tab to put it under the row above, Shift-Tab to bring it back", parent: write)
        let note = insert(text: "Press Shift-Return to add a note under a row", parent: write)
        setNote("Like this one. It shrinks to one line when you leave it.", for: note)
        insert(text: "Type **bold**, *italic* and `code` and it is styled as you go", parent: write)
        insert(text: "Paste a list and each line becomes a row", parent: write)

        // The dates are set as code, so editing the row does not give it one.
        let tasks = insert(text: "Tasks and dates", parent: guide)
        insert(text: "Type `[]` and a space to make a row a task", kind: .task, parent: tasks)
        insert(text: "Press ⌘Return to complete it", kind: .task, parent: tasks)
        insert(text: "Type `@fri`, `@tomorrow` or `@+3d` and a space to give it a date", kind: .task, parent: tasks)
        insert(text: "Press ⌘T for everything due today or overdue", kind: .task, parent: tasks)

        let find = insert(text: "Find and focus", parent: guide)
        insert(text: "Press ⌘K to find any row, tag or command", parent: find)
        insert(text: "Click a bullet to zoom into it, press ⌘[ to come back", parent: find)
        insert(text: "Press ⌥⌘← to collapse a row, ⌥⌘→ to expand it", parent: find)
        insert(text: "Tag rows like #work, then click the tag to filter by it", parent: find)

        let move = insert(text: "Rearrange", parent: guide)
        insert(text: "Drag a bullet, or press ⇧⌘↑ and ⇧⌘↓", parent: move)
        insert(text: "Press ⇧⌘M to send a row anywhere in the outline", parent: move)
        insert(text: "Press Shift with ↑ or ↓ to select several rows", parent: move)

        let files = insert(text: "Your files", parent: guide)
        insert(text: "Import Markdown, OPML or plain text with ⇧⌘I", parent: files)
        insert(text: "Export Markdown with ⇧⌘E, or OPML from the File menu", parent: files)
        insert(text: "Aras keeps dated backups. Restore one from the File menu", parent: files)

        // The basics are open. The rest is there to be opened.
        for group in [find, move, files] {
            toggleCollapsed(group)
        }
        return guide
    }
}

extension OutlineStore {
    private static let guideKey = "GuideRow"

    /// Remembers which row is the guide, wherever it is moved and whatever it
    /// is renamed to.
    static func rememberGuide(_ id: UUID) {
        UserDefaults.standard.set(id.uuidString, forKey: guideKey)
    }

    /// Zooms into the guide. If it was deleted or emptied, a new one is added
    /// at the end of the outline first, as one undo step.
    func showGuide() {
        var guide = UserDefaults.standard.string(forKey: Self.guideKey).flatMap(UUID.init)
        if let id = guide, !outline.hasChildren(id) {
            guide = nil
        }
        let id = guide ?? update { $0.insertGuide() }
        Self.rememberGuide(id)
        if let first = outline.children(of: id).first {
            show(first.id, zoomedTo: id)
        }
    }
}
