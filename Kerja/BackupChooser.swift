import OutlineCore
import SwiftUI

/// Lists the backups with a look inside each, and restores one.
struct BackupChooser: View {
    let store: OutlineStore
    @Environment(\.dismiss) private var dismiss
    @State private var backups: [OutlineBackups.Backup] = []
    @State private var selection: OutlineBackups.Backup.ID?
    @State private var preview = Preview.loading

    /// What the selected backup holds.
    private enum Preview {
        case loading
        case unreadable
        case outline(Outline, text: String)
    }

    /// A long outline is cut short in the preview.
    private static let previewLines = 300

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Restore from Backup")
                    .font(.headline)
                Text("The backup replaces your whole outline. The outline you have now is backed up first, and you can undo.")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if backups.isEmpty {
                ContentUnavailableView(
                    "No Backups Yet",
                    systemImage: "clock.arrow.circlepath",
                    description: Text("Kerja makes one when you start editing, then every hour while you work.")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                HStack(spacing: 12) {
                    List(backups, selection: $selection) { backup in
                        Text(backup.date, format: .dateTime.weekday().day().month().year().hour().minute())
                    }
                    .frame(width: 230)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                    previewPane
                }
            }

            HStack {
                if !backups.isEmpty {
                    Button("Show in Finder") { NSWorkspace.shared.open(store.backups.folder) }
                }
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Restore") {
                    if case .outline(let outline, _) = preview {
                        dismiss()
                        store.restore(outline)
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!canRestore)
            }
        }
        .padding(20)
        .frame(width: 680, height: 460)
        .onAppear {
            backups = store.backups.list()
            selection = backups.first?.id
        }
        .task(id: selection) { await loadPreview() }
    }

    private var canRestore: Bool {
        if case .outline = preview { true } else { false }
    }

    private var previewPane: some View {
        VStack(alignment: .leading, spacing: 6) {
            switch preview {
            case .loading:
                ProgressView()
                    .controlSize(.small)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .unreadable:
                Text("This backup cannot be read.")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .outline(let outline, let text):
                Text(outline.count == 1 ? "1 row" : "\(outline.count) rows")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                ScrollView {
                    Text(verbatim: text)
                        .font(.system(size: 12))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 6))
    }

    private func loadPreview() async {
        preview = .loading
        guard let url = selection else { return }
        let limit = Self.previewLines
        let loaded = await Task.detached(priority: .userInitiated) { () -> (Outline, String)? in
            guard let data = try? Data(contentsOf: url), let nodes = try? OutlineFile.nodes(from: data) else {
                return nil
            }
            let outline = Outline(nodes: nodes)
            let lines = outline.markdown(of: outline.children(of: nil).map(\.id))
                .split(separator: "\n", omittingEmptySubsequences: false)
            let text = lines.prefix(limit).joined(separator: "\n")
            return (outline, lines.count > limit ? text + "\n…" : text)
        }.value
        // Another backup was picked while this one was read.
        guard !Task.isCancelled else { return }
        preview = loaded.map { .outline($0.0, text: $0.1) } ?? .unreadable
    }
}
