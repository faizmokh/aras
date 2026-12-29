import SwiftUI

/// A cloud in the toolbar that shows how sync is doing. Clicking it says so in
/// words, with whatever there is to do about it. It is not there while sync is off.
struct SyncStatusButton: View {
    let sync: CloudSync
    @State private var isOpen = false
    /// Whether all has been well for a while, so the cloud can step back.
    @State private var isQuiet = false

    static func isShown(for status: CloudSync.Status) -> Bool {
        status != .off && status != .unavailable
    }

    var body: some View {
        let look = SyncLook(sync.status)
        Button {
            isOpen.toggle()
        } label: {
            Label(look.title, systemImage: look.symbol)
                .foregroundStyle(look.needsAttention ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
                .contentTransition(.symbolEffect(.replace))
                // The arrows turn while it works.
                .symbolEffect(.rotate.byLayer, options: .repeat(.continuous), isActive: sync.status == .syncing)
                .opacity(isQuiet ? 0.7 : 1)
        }
        .task(id: sync.status) {
            isQuiet = false
            guard sync.status == .upToDate else { return }
            try? await Task.sleep(for: .seconds(3))
            if !Task.isCancelled {
                withAnimation(.easeOut(duration: 0.4)) { isQuiet = true }
            }
        }
        .help(look.title)
        .accessibilityLabel("iCloud sync: \(look.title)")
        .popover(isPresented: $isOpen, arrowEdge: .bottom) {
            details(look)
        }
    }

    private func details(_ look: SyncLook) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            // With nothing to do, the state and the last sync are one line beside the button.
            let isBrief = !look.needsAttention && look.detail == nil
            HStack(alignment: isBrief ? .center : .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(look.title)
                        .font(.headline)
                        .foregroundStyle(look.needsAttention ? AnyShapeStyle(.orange) : AnyShapeStyle(.primary))
                    if isBrief {
                        lastSynced
                    }
                }
                Spacer(minLength: 8)
                if !look.needsAttention {
                    Button("Sync Now") { sync.syncNow() }
                        .controlSize(.small)
                        .disabled(sync.status == .syncing || sync.status == .connecting)
                }
            }
            if let detail = look.detail {
                Text(detail)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !isBrief {
                lastSynced
            }
            if look.needsAttention {
                HStack {
                    switch sync.status {
                    case .otherAccount:
                        Button("Use This Account") { act { sync.useCurrentAccount() } }
                        Button("Turn Off Sync") { act { sync.turnOff() } }
                    case .removed:
                        Button("Sync Again") { act { sync.turnOn() } }
                        Button("Keep Sync Off") { act { sync.turnOff() } }
                    case .signedOut:
                        Button("Open System Settings") {
                            act { NSWorkspace.shared.open(URL(filePath: "/System/Applications/System Settings.app")) }
                        }
                    default:
                        Button("Sync Now") { sync.syncNow() }
                    }
                }
                .controlSize(.small)
                .padding(.top, 4)
            }
        }
        .padding(14)
        .frame(width: 280, alignment: .leading)
    }

    @ViewBuilder private var lastSynced: some View {
        if let date = sync.lastSynced, sync.isOn {
            Text("Last synced \(date, format: .relative(presentation: .named))")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }

    private func act(_ action: () -> Void) {
        isOpen = false
        action()
    }
}

/// How each status looks and reads.
struct SyncLook {
    var title: String
    var detail: String?
    var symbol: String
    var needsAttention = false

    init(_ status: CloudSync.Status) {
        switch status {
        case .off, .unavailable:
            (title, symbol) = ("Sync is off", "icloud.slash")
        case .connecting:
            (title, symbol) = ("Connecting to iCloud", "icloud")
        case .signedOut:
            (title, symbol) = ("Not signed in to iCloud", "icloud.slash")
            detail = "Your outline is safe on this Mac. Sign in to iCloud to sync it."
            needsAttention = true
        case .otherAccount:
            (title, symbol) = ("Different iCloud account", "exclamationmark.icloud")
            detail = "This Mac is signed in to another iCloud account than before. Using it puts this outline together with anything Aras has in that account."
            needsAttention = true
        case .removed:
            (title, symbol) = ("Deleted from iCloud", "exclamationmark.icloud")
            detail = "Your outline was deleted from iCloud, so sync is off. Everything is still on this Mac."
            needsAttention = true
        case .syncing:
            (title, symbol) = ("Syncing", "arrow.triangle.2.circlepath.icloud")
        case .waiting(let count):
            (title, symbol) = (count == 1 ? "1 change to send" : "\(count) changes to send", "icloud.and.arrow.up")
            detail = "Saved on this Mac. It goes to iCloud when there is a connection."
        case .upToDate:
            (title, symbol) = ("Up to date", "checkmark.icloud")
        case .problem(let message):
            (title, symbol) = ("Sync needs attention", "exclamationmark.icloud")
            detail = message
            needsAttention = true
        }
    }
}
