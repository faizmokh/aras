import OutlineCore
import SwiftUI
#if DIRECT_DISTRIBUTION
import Sparkle
#endif

@main
struct ArasApp: App {
    @State private var store: OutlineStore
    @State private var sync: CloudSync
    #if DIRECT_DISTRIBUTION
    private let updates = SPUStandardUpdaterController(
        startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil
    )
    #endif

    init() {
        let store = OutlineStore()
        store.openLaunchPlace()
        _store = State(initialValue: store)
        let sync = CloudSync(store: store)
        _sync = State(initialValue: sync)
        #if DEBUG
        TestDriver.start(store: store, sync: sync)
        #endif
    }

    var body: some Scene {
        Window("Aras", id: "main") {
            ContentView(store: store, sync: sync)
        }
        // Tall enough for a new user to see the whole guide and the row under it.
        .defaultSize(width: 860, height: 720)
        .windowToolbarStyle(.unifiedCompact)
        .commands {
            #if DIRECT_DISTRIBUTION
            CommandGroup(after: .appInfo) {
                CheckForUpdates(updater: updates.updater)
            }
            #endif
            OutlineCommands(store: store, sync: sync)
        }

        Settings {
            SettingsView(store: store, sync: sync, automaticUpdates: automaticUpdates)
        }
    }

    private var automaticUpdates: Binding<Bool>? {
        #if DIRECT_DISTRIBUTION
        let updater = updates.updater
        return Binding(
            get: { updater.automaticallyChecksForUpdates },
            set: { updater.automaticallyChecksForUpdates = $0 }
        )
        #else
        return nil
        #endif
    }
}

#if DIRECT_DISTRIBUTION
private struct CheckForUpdates: View {
    let updater: SPUUpdater
    @State private var canCheck = false

    var body: some View {
        Button("Check for Updates…") { updater.checkForUpdates() }
            .disabled(!canCheck)
            .onReceive(updater.publisher(for: \.canCheckForUpdates)) { canCheck = $0 }
    }
}
#endif

/// The Outline menu. Each item acts on the row that has the caret. The Today
/// list is flat, so the items that change structure are off while it shows.
private struct OutlineCommands: Commands {
    let store: OutlineStore
    let sync: CloudSync

    var body: some Commands {
        CommandGroup(after: .appSettings) {
            Toggle("Sync with iCloud", isOn: Binding(
                get: { sync.isOn },
                set: { $0 ? sync.turnOn() : sync.turnOff() }
            ))
            .disabled(sync.status == .unavailable || store.isSavingBlocked)
            Button("Sync Now") { sync.syncNow() }
                .disabled(!sync.isOn)
        }

        CommandGroup(after: .saveItem) {
            Button("Import…") { store.chooseImport() }
                .keyboardShortcut("i", modifiers: [.command, .shift])
            Menu("Export") {
                // The shortcut goes to the format chosen in Settings.
                let preferred = AppSettings.shared.exportFormat
                let shortcut = KeyboardShortcut("e", modifiers: [.command, .shift])
                Button("Markdown…") { store.chooseExport(as: .markdown) }
                    .keyboardShortcut(preferred == .markdown ? shortcut : nil)
                Button("OPML…") { store.chooseExport(as: .opml) }
                    .keyboardShortcut(preferred == .opml ? shortcut : nil)
            }
            Divider()
            Button("Restore from Backup…") { store.chooseBackup() }
                .disabled(store.isSavingBlocked)
        }

        CommandGroup(after: .pasteboard) {
            Divider()
            Button("Find…") { store.togglePalette() }
                .keyboardShortcut("f", modifiers: .command)
            Button("Command Palette…") { store.togglePalette() }
                .keyboardShortcut("k", modifiers: .command)
        }

        CommandGroup(before: .toolbar) {
            Button("Today") { store.toggleToday() }
                .keyboardShortcut("t", modifiers: .command)
            Divider()
        }

        CommandGroup(replacing: .help) {
            Button("Aras Guide") { store.showGuide() }
        }

        CommandMenu("Outline") {
            Button("Complete") { store.perform(.toggleCompleted) }
                .keyboardShortcut(.return, modifiers: .command)
            Button("Note") { store.perform(.toggleNote) }
                .keyboardShortcut(.return, modifiers: .shift)

            Divider()

            Button("Indent") { store.perform(.indent) }
                .disabled(store.isShowingToday)
            Button("Outdent") { store.perform(.outdent) }
                .disabled(store.isShowingToday)
            Button("Move Up") { store.perform(.moveUp) }
                .disabled(store.isShowingToday)
                .keyboardShortcut(.upArrow, modifiers: [.command, .shift])
            Button("Move Down") { store.perform(.moveDown) }
                .disabled(store.isShowingToday)
                .keyboardShortcut(.downArrow, modifiers: [.command, .shift])
            Button("Move to…") { store.perform(.moveTo) }
                .keyboardShortcut("m", modifiers: [.command, .shift])

            Divider()

            Button("Collapse") { store.perform(.collapse) }
                .disabled(store.isShowingToday)
                .keyboardShortcut(.leftArrow, modifiers: [.command, .option])
            Button("Expand") { store.perform(.expand) }
                .disabled(store.isShowingToday)
                .keyboardShortcut(.rightArrow, modifiers: [.command, .option])
            Button("Zoom In") { store.perform(.zoomIn) }
                .keyboardShortcut("]", modifiers: .command)
            Button("Zoom Out") { store.perform(.zoomOut) }
                .keyboardShortcut("[", modifiers: .command)

            Divider()

            Button("Delete Row") { store.perform(.deleteRow) }
                .keyboardShortcut(.delete, modifiers: [.command, .shift])
        }
    }
}
