import OutlineCore
import SwiftUI

struct ContentView: View {
    @State private var store = OutlineStore()

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ZoomHeader(store: store)
            OutlineEditor(store: store, rootID: store.zoomRootID)
        }
        .frame(minWidth: 480, minHeight: 360)
        .background(Color(nsColor: .textBackgroundColor))
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
            store.saveNow()
        }
    }
}

/// The breadcrumb and title of the bullet the window is zoomed into.
private struct ZoomHeader: View {
    let store: OutlineStore

    var body: some View {
        if let rootID = store.zoomRootID, let root = store.outline[rootID] {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 4) {
                    crumb("Home", target: nil)
                    ForEach(store.outline.ancestors(of: rootID)) { ancestor in
                        Image(systemName: "chevron.right").font(.caption2)
                        crumb(title(of: ancestor), target: ancestor.id)
                    }
                }
                .foregroundStyle(.secondary)

                Text(title(of: root))
                    .font(.title2.bold())
                    .lineLimit(2)
            }
            .padding(.horizontal, 28)
            .padding(.top, 16)
            .padding(.bottom, 8)
        }
    }

    private func crumb(_ title: String, target: UUID?) -> some View {
        Button(title) { store.zoomRootID = target }
            .buttonStyle(.plain)
            .lineLimit(1)
    }

    private func title(of node: OutlineNode) -> String {
        node.text.isEmpty ? "Untitled" : node.text
    }
}
