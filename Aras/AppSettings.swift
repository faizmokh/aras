import AppKit
import Observation
import OutlineCore

/// What the user chose in Settings. Each choice is kept in the user defaults
/// and takes effect as it is made.
@MainActor
@Observable
final class AppSettings {
    static let shared = AppSettings()

    enum Theme: String, CaseIterable, Identifiable {
        case system, light, dark
        var id: Self { self }
        var title: String {
            switch self {
            case .system: "System"
            case .light: "Light"
            case .dark: "Dark"
            }
        }
    }

    enum Typeface: RawRepresentable, Hashable, Identifiable {
        case system, serif, mono
        /// A font family installed on the Mac, by its name.
        case family(String)

        static let builtIn: [Typeface] = [.system, .serif, .mono]
        private static let familyPrefix = "family:"

        init?(rawValue: String) {
            switch rawValue {
            case "system": self = .system
            case "serif": self = .serif
            case "mono": self = .mono
            default:
                guard rawValue.hasPrefix(Self.familyPrefix) else { return nil }
                self = .family(String(rawValue.dropFirst(Self.familyPrefix.count)))
            }
        }

        var rawValue: String {
            switch self {
            case .system: "system"
            case .serif: "serif"
            case .mono: "mono"
            case .family(let name): Self.familyPrefix + name
            }
        }

        var id: Self { self }
        var title: String {
            switch self {
            case .system: "System"
            case .serif: "Serif"
            case .mono: "Mono"
            case .family(let name): NSFontManager.shared.localizedName(forFamily: name, face: nil)
            }
        }

        /// The families installed on this Mac that can be written in, which
        /// leaves out those with only symbols. Away from the main thread, as
        /// the first look at every font can take a second.
        @concurrent static func installed() async -> [Typeface] {
            let names = CTFontManagerCopyAvailableFontFamilyNames() as? [String] ?? []
            return names.filter { name in
                guard !name.hasPrefix(".") else { return false }
                let descriptor = CTFontDescriptorCreateWithAttributes([kCTFontFamilyNameAttribute: name] as CFDictionary)
                let font = CTFontCreateWithFontDescriptor(descriptor, 14, nil)
                return !(CTFontCopySupportedLanguages(font) as? [String] ?? []).isEmpty
            }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
            .map(Typeface.family)
        }
    }

    enum RowSpacing: String, CaseIterable, Identifiable {
        case compact, comfortable
        var id: Self { self }
        var title: String { self == .compact ? "Compact" : "Comfortable" }
    }

    enum ColumnWidth: String, CaseIterable, Identifiable {
        case narrow, medium, wide
        var id: Self { self }
        var title: String {
            switch self {
            case .narrow: "Narrow"
            case .medium: "Medium"
            case .wide: "Wide"
            }
        }

        var points: CGFloat {
            switch self {
            case .narrow: 520
            case .medium: 640
            case .wide: 800
            }
        }
    }

    enum CompletedTasks: String, CaseIterable, Identifiable {
        /// Ticked, and otherwise like any other row.
        case show
        /// Greyed and struck through.
        case dim
        /// Left out of the outline.
        case hide
        var id: Self { self }
        var title: String {
            switch self {
            case .show: "Show"
            case .dim: "Dim"
            case .hide: "Hide"
            }
        }
    }

    enum LaunchPlace: String, CaseIterable, Identifiable {
        case top, lastPlace, today
        var id: Self { self }
        var title: String {
            switch self {
            case .top: "The top of the outline"
            case .lastPlace: "Where I left off"
            case .today: "Today"
            }
        }
    }

    enum ExportFormat: String, CaseIterable, Identifiable {
        case markdown, opml
        var id: Self { self }
        var title: String { self == .markdown ? "Markdown" : "OPML" }
        var format: OutlineExchange.Format { self == .markdown ? .markdown : .opml }
    }

    static let textSizes: ClosedRange<Int> = 13...17
    /// How long backups are kept, in days.
    static let backupRetentions = [30, 90, 365]
    /// Read where the backups are pruned, which is not on the main thread.
    nonisolated static let backupRetentionKey = "BackupRetentionDays"
    nonisolated static let lastZoomKey = "LastZoomRoot"

    // MARK: Appearance

    var theme: Theme { didSet { save(theme, "Theme"); applyTheme() } }
    var typeface: Typeface { didSet { save(typeface, "Typeface"); styleChanged() } }
    var textSize: Int { didSet { defaults.set(textSize, forKey: "TextSize"); styleChanged() } }
    var rowSpacing: RowSpacing { didSet { save(rowSpacing, "RowSpacing"); styleChanged() } }
    var columnWidth: ColumnWidth { didSet { save(columnWidth, "ColumnWidth"); styleChanged() } }

    // MARK: Editor

    var usesSmartPunctuation: Bool { didSet { defaults.set(usesSmartPunctuation, forKey: "SmartPunctuation"); styleChanged() } }
    var checksSpelling: Bool { didSet { defaults.set(checksSpelling, forKey: "CheckSpelling"); styleChanged() } }

    // MARK: Tasks

    var completedTasks: CompletedTasks { didSet { save(completedTasks, "CompletedTasks"); styleChanged() } }
    var showsDockBadge: Bool { didSet { defaults.set(showsDockBadge, forKey: "DockBadge") } }

    // MARK: General

    var launchPlace: LaunchPlace { didSet { save(launchPlace, "LaunchPlace") } }

    // MARK: Backups and export

    var backupRetentionDays: Int { didSet { defaults.set(backupRetentionDays, forKey: Self.backupRetentionKey) } }
    var exportFormat: ExportFormat { didSet { save(exportFormat, "ExportFormat") } }

    /// Goes up when a choice changes how rows look or behave. The editor is
    /// built again for each value, since its rows keep what they measured.
    private(set) var styleVersion = 0

    @ObservationIgnored private let defaults = UserDefaults.standard

    private init() {
        let defaults = UserDefaults.standard
        func choice<T: RawRepresentable>(_ key: String, _ fallback: T) -> T where T.RawValue == String {
            defaults.string(forKey: key).flatMap(T.init(rawValue:)) ?? fallback
        }
        func flag(_ key: String, _ fallback: Bool) -> Bool {
            defaults.object(forKey: key) == nil ? fallback : defaults.bool(forKey: key)
        }
        theme = choice("Theme", .system)
        typeface = choice("Typeface", .system)
        let size = defaults.object(forKey: "TextSize") == nil ? 14 : defaults.integer(forKey: "TextSize")
        textSize = min(max(size, Self.textSizes.lowerBound), Self.textSizes.upperBound)
        rowSpacing = choice("RowSpacing", .comfortable)
        columnWidth = choice("ColumnWidth", .medium)
        usesSmartPunctuation = flag("SmartPunctuation", false)
        checksSpelling = flag("CheckSpelling", true)
        completedTasks = choice("CompletedTasks", .dim)
        showsDockBadge = flag("DockBadge", false)
        launchPlace = choice("LaunchPlace", .top)
        let days = defaults.integer(forKey: Self.backupRetentionKey)
        backupRetentionDays = Self.backupRetentions.contains(days) ? days : 365
        exportFormat = choice("ExportFormat", .markdown)
    }

    private func save<T: RawRepresentable>(_ value: T, _ key: String) where T.RawValue == String {
        defaults.set(value.rawValue, forKey: key)
    }

    private func styleChanged() {
        RowStyle.settingsChanged()
        styleVersion += 1
    }

    /// Light or dark for the whole app, or whatever the Mac is set to.
    func applyTheme() {
        switch theme {
        case .system: NSApp?.appearance = nil
        case .light: NSApp?.appearance = NSAppearance(named: .aqua)
        case .dark: NSApp?.appearance = NSAppearance(named: .darkAqua)
        }
    }
}
