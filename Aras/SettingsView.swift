import OutlineCore
import SwiftUI

/// The Settings window: three tabs in the toolbar, and a window as tall as the tab chosen.
struct SettingsView: View {
    let store: OutlineStore
    let sync: CloudSync
    /// Whether the app looks for updates by itself. Nil in a build the App Store updates.
    var automaticUpdates: Binding<Bool>?

    private enum Pane: String {
        case general, appearance, sync
    }

    /// The tab last looked at, which the window opens with.
    @AppStorage("SettingsSection") private var pane = Pane.general

    var body: some View {
        let settings = Bindable(AppSettings.shared)
        TabView(selection: $pane) {
            Tab("General", systemImage: "gearshape", value: Pane.general) {
                page { GeneralSettings(settings: settings, store: store, automaticUpdates: automaticUpdates) }
            }
            Tab("Appearance", systemImage: "paintpalette", value: Pane.appearance) {
                page { AppearanceSettings(settings: settings) }
            }
            Tab("Sync", systemImage: "icloud", value: Pane.sync) {
                page { SyncSettings(settings: settings, store: store, sync: sync) }
            }
        }
        .frame(width: 480)
    }

    /// A tab's settings, no taller than they need, so the window fits them.
    private func page(@ViewBuilder _ content: () -> some View) -> some View {
        Form(content: content)
            .formStyle(.grouped)
            .scrollDisabled(true)
            .fixedSize(horizontal: false, vertical: true)
    }
}

private struct GeneralSettings: View {
    let settings: Bindable<AppSettings>
    let store: OutlineStore
    let automaticUpdates: Binding<Bool>?

    var body: some View {
        SwiftUI.Section {
            Picker("Open Aras at", selection: settings.launchPlace) {
                ForEach(AppSettings.LaunchPlace.allCases) { Text($0.title).tag($0) }
            }
            if let automaticUpdates {
                UpdatesToggle(isOn: automaticUpdates)
            }
        }
        SwiftUI.Section("Editing") {
            Toggle("Check spelling while typing", isOn: settings.checksSpelling)
            Toggle(isOn: settings.usesSmartPunctuation) {
                Text("Smart quotes and dashes")
                Text("Turns straight quotes into curly ones, and two hyphens into a dash.")
            }
        }
        SwiftUI.Section("Tasks") {
            Picker(selection: settings.completedTasks) {
                ForEach(AppSettings.CompletedTasks.allCases) { Text($0.title).tag($0) }
            } label: {
                Text("Completed tasks")
                Text(completedHint)
            }
            Toggle(isOn: settings.showsDockBadge) {
                Text("Show tasks due on the Dock icon")
                Text("The number of tasks due today or overdue.")
            }
            .onChange(of: settings.wrappedValue.showsDockBadge) { store.updateDockBadge() }
        }
    }

    private var completedHint: String {
        switch settings.wrappedValue.completedTasks {
        case .show: "Ticked, and otherwise like any other row."
        case .dim: "Greyed and struck through."
        case .hide: "Left out of the outline, with the rows under them. Search still finds them."
        }
    }
}

/// The updater does not say when its setting changes, so the switch keeps its own copy.
private struct UpdatesToggle: View {
    let isOn: Binding<Bool>
    @State private var shown: Bool

    init(isOn: Binding<Bool>) {
        self.isOn = isOn
        _shown = State(initialValue: isOn.wrappedValue)
    }

    var body: some View {
        Toggle("Check for updates automatically", isOn: $shown)
            .onChange(of: shown) { _, new in isOn.wrappedValue = new }
    }
}

private struct AppearanceSettings: View {
    let settings: Bindable<AppSettings>
    @State private var installedFonts: [AppSettings.Typeface] = []

    var body: some View {
        SwiftUI.Section {
            Picker("Appearance", selection: settings.theme) {
                ForEach(AppSettings.Theme.allCases) { Text($0.title).tag($0) }
            }
        }
        SwiftUI.Section("Text") {
            Picker("Font", selection: settings.typeface) {
                ForEach(AppSettings.Typeface.builtIn) { Text($0.title).tag($0) }
                Divider()
                if case .family(let name) = settings.wrappedValue.typeface, !installedFonts.contains(.family(name)) {
                    // Kept in the list, so the choice still shows if the font was removed.
                    Text(name).tag(AppSettings.Typeface.family(name))
                }
                ForEach(installedFonts) { Text($0.title).tag($0) }
            }
            .task { installedFonts = await AppSettings.Typeface.installed() }
            Picker("Text size", selection: settings.textSize) {
                ForEach(Array(AppSettings.textSizes), id: \.self) { Text("\($0) pt").tag($0) }
            }
        }
        SwiftUI.Section("Layout") {
            Picker("Row spacing", selection: settings.rowSpacing) {
                ForEach(AppSettings.RowSpacing.allCases) { Text($0.title).tag($0) }
            }
            Picker("Outline width", selection: settings.columnWidth) {
                ForEach(AppSettings.ColumnWidth.allCases) { Text($0.title).tag($0) }
            }
        }
    }
}

private struct SyncSettings: View {
    let settings: Bindable<AppSettings>
    let store: OutlineStore
    let sync: CloudSync
    @Environment(\.openWindow) private var openWindow
    @State private var lastBackup: Date?

    var body: some View {
        SwiftUI.Section("iCloud") {
            Toggle("Sync with iCloud", isOn: Binding(
                get: { sync.isOn },
                set: { $0 ? sync.turnOn() : sync.turnOff() }
            ))
            .disabled(sync.status == .unavailable || store.isSavingBlocked)
            if sync.status == .unavailable {
                Text("This build of Aras is not set up for iCloud.")
                    .foregroundStyle(.secondary)
            } else if sync.isOn {
                let look = SyncLook(sync.status)
                LabeledContent {
                    Button("Sync Now") { sync.syncNow() }
                        .disabled(sync.status == .syncing || sync.status == .connecting)
                } label: {
                    Text(look.title)
                    if let date = sync.lastSynced {
                        Text("Last synced \(date, format: .relative(presentation: .named))")
                    }
                }
            }
        }
        SwiftUI.Section("Backups") {
            Picker(selection: settings.backupRetentionDays) {
                Text("1 month").tag(30)
                Text("3 months").tag(90)
                Text("1 year").tag(365)
            } label: {
                Text("Keep backups for")
                Text("Older ones are removed when the next backup is made.")
            }
            LabeledContent {
                Button("Show in Finder") { NSWorkspace.shared.open(store.backups.folder) }
                    .disabled(lastBackup == nil)
                Button("Restore…") {
                    // The list of backups opens on the outline's window.
                    openWindow(id: "main")
                    store.chooseBackup()
                }
                .disabled(store.isSavingBlocked)
            } label: {
                Text("Last backup")
                if let lastBackup {
                    Text(lastBackup, format: .dateTime.weekday().day().month().hour().minute())
                } else {
                    Text("None yet")
                }
            }
        }
        .onAppear { lastBackup = store.backups.list().first?.date }
        SwiftUI.Section("Export") {
            Picker(selection: settings.exportFormat) {
                ForEach(AppSettings.ExportFormat.allCases) { Text($0.title).tag($0) }
            } label: {
                Text("Default format")
                Text("What ⇧⌘E exports as.")
            }
        }
    }
}
