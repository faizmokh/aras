import AppKit
import OutlineCore
import UniformTypeIdentifiers

/// Import and export: the panels, and what they do to the outline.
extension OutlineStore {
    // MARK: Export

    /// The row the window is zoomed into, or `nil` for the whole outline.
    /// Today lists tasks from everywhere, so there it is the whole outline.
    private var exportRoot: OutlineNode? {
        isShowingToday ? nil : zoomRootID.flatMap { outline[$0] }
    }

    /// The current view as a file. A filter and collapsed rows make no difference.
    func exportData(as format: OutlineExchange.Format) -> Data {
        let root = exportRoot
        let ids = root.map { [$0.id] } ?? outline.children(of: nil).map(\.id)
        return OutlineExchange.data(for: ids, in: outline, as: format, title: exportName)
    }

    /// A file name made from the title of the current view.
    var exportName: String {
        guard let root = exportRoot else { return "Kerja" }
        let plain = root.text.filter { !"*`~".contains($0) }
        let name = String(plain.map { "/:\\".contains($0) || $0.isNewline ? "-" : $0 }.prefix(60))
            .trimmingCharacters(in: CharacterSet(charactersIn: " ._#"))
        return name.isEmpty ? "Untitled" : name
    }

    func chooseExport(as format: OutlineExchange.Format) {
        closePalette()
        let panel = NSSavePanel()
        panel.allowedContentTypes = [format == .opml ? .opml : .markdownFile]
        panel.nameFieldStringValue = exportName
        panel.message = exportRoot == nil
            ? "Exports your whole outline."
            : "Exports the row you are zoomed into and everything under it."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try exportData(as: format).write(to: url, options: .atomic)
        } catch {
            Self.warn("Kerja could not export your outline.", error.localizedDescription)
        }
    }

    // MARK: Import

    func chooseImport() {
        closePalette()
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.opml, .markdownFile, .plainText]
        panel.allowsMultipleSelection = true
        panel.message = "Each file is added as a new row at the end of your outline."
        panel.prompt = "Import"
        guard panel.runModal() == .OK else { return }
        let problems = importFiles(panel.urls)
        if !problems.isEmpty {
            Self.warn(
                problems.count == 1 ? "Kerja could not import a file." : "Kerja could not import \(problems.count) files.",
                problems.joined(separator: "\n")
            )
        }
    }

    /// Adds each file as a row at the end of the outline, named after the file,
    /// and shows the first. All of them are one undo step. Returns a line for
    /// each file that could not be read.
    func importFiles(_ urls: [URL]) -> [String] {
        var problems: [String] = []
        var files: [(name: String, nodes: [OutlineNode])] = []
        for url in urls {
            do {
                let data = try Data(contentsOf: url)
                let isOPML = url.pathExtension.lowercased() == "opml"
                let nodes = try OutlineExchange.nodes(from: data, isOPML: isOPML)
                files.append((url.deletingPathExtension().lastPathComponent, nodes))
            } catch OutlineExchange.Problem.empty {
                problems.append("“\(url.lastPathComponent)” has nothing in it to import.")
            } catch OutlineExchange.Problem.unreadable {
                problems.append("“\(url.lastPathComponent)” is not a file Kerja can read.")
            } catch {
                problems.append("“\(url.lastPathComponent)”: \(error.localizedDescription)")
            }
        }
        guard !files.isEmpty else { return problems }

        let added = update { outline in
            files.map { file in
                let row = outline.insert(text: file.name)
                _ = outline.insertCopies(of: file.nodes, parent: row, at: 0)
                return row
            }
        }
        if let first = added.first {
            // The editor lists the new rows, then goes to the first of them.
            onRestore?(nil)
            jump(to: first)
        }
        return problems
    }

    private static func warn(_ message: String, _ detail: String) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = message
        alert.informativeText = detail
        alert.runModal()
    }
}

extension UTType {
    static let opml = UTType(filenameExtension: "opml") ?? .xml
    static let markdownFile = UTType(filenameExtension: "md") ?? .plainText
}
