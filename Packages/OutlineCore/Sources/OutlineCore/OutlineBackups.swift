import Foundation

/// Dated copies of the outline file, kept in a folder of their own. Each is
/// named for when the outline in it was saved.
///
/// Every copy from the last day is kept, then the last of each day for a
/// month, then the last of each week for a year, or for less if asked.
public struct OutlineBackups: Sendable {
    public struct Backup: Identifiable, Hashable, Sendable {
        public let url: URL
        /// When the outline in the backup was saved.
        public let date: Date

        public var id: URL { url }
    }

    /// While the outline is being edited, a copy is made this often.
    public static let interval: TimeInterval = 60 * 60

    /// How many days a backup is kept at most, unless a shorter time is asked for.
    public static let longestKept = 365

    public let folder: URL

    public init(folder: URL) {
        self.folder = folder
    }

    /// The backups there are, newest first. Files that are not backups are left out.
    public func list() -> [Backup] {
        let urls = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return urls
            .compactMap { url in Self.date(fromName: url.lastPathComponent).map { Backup(url: url, date: $0) } }
            .sorted { $0.date > $1.date }
    }

    /// Copies the outline file as it is on disk, before a save replaces it.
    /// Unless `always`, it does so only if the last backup is an interval old.
    /// Backups older than `keepingDays` are removed as a new one is made.
    /// Returns whether it made a copy.
    @discardableResult
    public func backUp(
        _ file: URL,
        always: Bool,
        keepingDays: Int = OutlineBackups.longestKept,
        now: Date = Date()
    ) throws -> Bool {
        let manager = FileManager.default
        guard manager.fileExists(atPath: file.path) else { return false }
        let attributes = try manager.attributesOfItem(atPath: file.path)
        let saved = attributes[.modificationDate] as? Date ?? now
        if !always, let newest = list().first, abs(saved.timeIntervalSince(newest.date)) < Self.interval {
            return false
        }
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        let copy = folder.appending(path: Self.name(for: saved))
        if manager.fileExists(atPath: copy.path) {
            // Saved twice within a millisecond, or already copied.
            return false
        }
        try manager.copyItem(at: file, to: copy)
        prune(now: now, keepingDays: keepingDays)
        return true
    }

    private func prune(now: Date, keepingDays: Int) {
        let backups = list()
        let kept = Self.kept(backups.map(\.date), now: now, keepingDays: keepingDays)
        for backup in backups where !kept.contains(backup.date) {
            try? FileManager.default.removeItem(at: backup.url)
        }
    }

    /// Which of the dates to keep. The newest always is.
    static func kept(
        _ dates: [Date],
        now: Date,
        keepingDays: Int = OutlineBackups.longestKept,
        calendar: Calendar = .current
    ) -> Set<Date> {
        let day: TimeInterval = 24 * 60 * 60
        var kept: Set<Date> = []
        var periods: Set<Date> = []
        for date in dates.sorted(by: >) {
            let age = now.timeIntervalSince(date)
            if kept.isEmpty || age <= day {
                kept.insert(date)
                continue
            }
            guard age <= Double(min(max(keepingDays, 1), longestKept)) * day else { continue }
            let unit: Calendar.Component = age <= 30 * day ? .day : .weekOfYear
            // Newest first, so the first one met in a period is its last.
            if let period = calendar.dateInterval(of: unit, for: date)?.start, periods.insert(period).inserted {
                kept.insert(date)
            }
        }
        return kept
    }

    // MARK: Names

    private static let prefix = "outline-"
    private static let suffix = ".json"

    /// In UTC, so the clocks going back cannot give two backups one name.
    private static let style = Date.VerbatimFormatStyle(
        format: "\(year: .defaultDigits)-\(month: .twoDigits)-\(day: .twoDigits)T\(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased))\(minute: .twoDigits)\(second: .twoDigits).\(secondFraction: .fractional(3))Z",
        locale: Locale(identifier: "en_US_POSIX"),
        timeZone: .gmt,
        calendar: Calendar(identifier: .gregorian)
    )

    static func name(for date: Date) -> String {
        prefix + date.formatted(style) + suffix
    }

    static func date(fromName name: String) -> Date? {
        guard name.hasPrefix(prefix), name.hasSuffix(suffix) else { return nil }
        return try? Date(String(name.dropFirst(prefix.count).dropLast(suffix.count)), strategy: style.parseStrategy)
    }
}
