import Foundation
import OutlineCore

/// The guide to what Aras does. It is made of ordinary rows, so trying a
/// feature on the guide is how to learn it.
extension Outline {
    /// What a new user sees on first launch: the guide, and an empty row under
    /// it, which gets the caret.
    static func firstLaunch() -> (outline: Outline, guide: UUID, empty: UUID) {
        var outline = Outline()
        let guide = outline.insertGuide()
        let empty = outline.insert(text: "")
        return (outline, guide, empty)
    }

    /// Adds the guide at the end of the top level and returns its row. It is
    /// kept short enough to fit in the window with every row open.
    mutating func insertGuide() -> UUID {
        let guide = insert(text: "Aras guide")
        insert(text: "This is a quick tour. Try things out right here, and delete it when you’re done.", parent: guide)

        // A feature and how to use it, with anything more to know in a row under it.
        let features: [(text: String, more: String?)] = [
            ("**Rows:** Just start typing. Hit Return whenever you want another row.", nil),
            ("**Nesting:** Tab tucks a row under the one above it. ⇧Tab brings it back out.", nil),
            ("**Notes:** Press ⇧Return to write more detail underneath a row.", nil),
            ("**Styling:** **Bold**, *italic* and `code` work the way they do in Markdown.", nil),
            ("**Pasting:** Paste a list from anywhere, and each line gets its own row.", nil),
            ("**Tasks:** Start a row with [] and a space.", "When it’s done, press ⌘Return."),
            ("**Due dates:** Type @fri or @tomorrow in a task, then a space.", "For a few days from now, try @+3d."),
            ("**Today:** ⌘T shows what’s due today, and anything you’ve missed.", nil),
            ("**Search:** Lost something? Press ⌘K and type any part of it.", nil),
            ("**Tags:** Add one like #work, then click it to see every row that has it.", nil),
            ("**Zoom:** Click a bullet to focus on just that part.", "⌘[ takes you back."),
            ("**Folding:** Click the arrow next to a row to hide what’s under it.", nil),
            ("**Moving:** Drag a row by its bullet.", "If it’s going far, press ⇧⌘M and pick a place."),
            ("**Selecting:** Hold Shift and press ↑ or ↓ to pick a few rows.", "Then move, finish or delete them together."),
            ("**Import and export:** ⇧⌘I brings an outline in. ⇧⌘E takes yours out.", nil),
            ("**Backups:** Aras makes them as you work. Restore one from the File menu.", nil),
        ]
        for feature in features {
            let row = insert(text: feature.text, parent: guide)
            if let more = feature.more {
                insert(text: more, parent: row)
            }
        }
        return guide
    }
}

extension OutlineStore {
    /// Whether the outline is still what a new user sees, with nothing in it
    /// that is theirs.
    var isUntouched: Bool { outline.readsLike(Outline.firstLaunch().outline) }

    /// Guides at the top level that are just as they were made.
    var untouchedGuides: [UUID] {
        let (original, guide, _) = Outline.firstLaunch()
        guard let title = original[guide]?.text else { return [] }
        return outline.children(of: nil).filter {
            $0.text == title && $0.note.isEmpty && !$0.isCompleted && outline.readsLike(original, under: $0.id, guide)
        }.map(\.id)
    }

    private static let guideKey = "GuideRow"

    /// Remembers which row is the guide, wherever it is moved and whatever it
    /// is renamed to.
    static func rememberGuide(_ id: UUID) {
        // A test run must not change where the real outline has its guide.
        guard !CloudSetup.isTestRun else { return }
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
