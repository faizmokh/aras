import Foundation
import Observation
import OutlineCore

/// Owns the outline for the window and saves it to disk.
///
/// The JSON file is a placeholder until SwiftData and CloudKit sync replace it.
@MainActor
@Observable
final class OutlineStore {
    private(set) var outline: Outline
    var zoomRootID: UUID?

    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private let fileURL: URL

    init() {
        let url = URL.applicationSupportDirectory
            .appending(path: "Kerja", directoryHint: .isDirectory)
            .appending(path: "outline.json")
        fileURL = url
        if let data = try? Data(contentsOf: url),
           let nodes = try? JSONDecoder().decode([OutlineNode].self, from: data) {
            outline = Outline(nodes: nodes)
        } else {
            outline = .sample
        }
    }

    /// Every change to the outline goes through here so it gets saved.
    @discardableResult
    func update<T>(_ change: (inout Outline) -> T) -> T {
        let result = change(&outline)
        scheduleSave()
        return result
    }

    func saveNow() {
        saveTask?.cancel()
        do {
            try FileManager.default.createDirectory(
                at: fileURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try JSONEncoder().encode(outline.allNodes).write(to: fileURL, options: .atomic)
        } catch {
            NSLog("Kerja could not save the outline: \(error)")
        }
    }

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled else { return }
            self?.saveNow()
        }
    }
}

extension Outline {
    /// What a new user sees on first launch.
    static var sample: Outline {
        var outline = Outline()
        let welcome = outline.insert(text: "Welcome to **Kerja**")
        outline.insert(text: "Press *Return* for a new bullet", parent: welcome)
        outline.insert(text: "Press `Tab` and `Shift-Tab` to indent and outdent", parent: welcome)
        outline.insert(text: "Click a bullet to zoom into it", parent: welcome)
        let tasks = outline.insert(text: "Tasks")
        outline.insert(text: "Type `[]` and a space to start a task", kind: .task, parent: tasks)
        outline.insert(text: "Press Command-Return to complete one", kind: .task, parent: tasks)
        return outline
    }
}
