import Foundation
import Testing
@testable import OutlineCore

@Suite struct OutlineBackupsTests {
    private let now = Date(timeIntervalSinceReferenceDate: 800_000_000)
    private let hour: TimeInterval = 3600

    /// Runs with an outline file and an empty backup folder of its own.
    private func withFolder(_ body: (URL, OutlineBackups) throws -> Void) throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "backups-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try body(folder.appending(path: "outline.json"), OutlineBackups(folder: folder.appending(path: "Backups")))
    }

    private func save(_ text: String, to file: URL, at date: Date) throws {
        try Data(text.utf8).write(to: file)
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: file.path)
    }

    @Test func namesReadBack() throws {
        let date = Date(timeIntervalSinceReferenceDate: 800_000_000.25)
        let name = OutlineBackups.name(for: date)
        #expect(name == "outline-2026-05-09T061320.250Z.json")
        let read = try #require(OutlineBackups.date(fromName: name))
        #expect(abs(read.timeIntervalSince(date)) < 0.001)
        #expect(OutlineBackups.date(fromName: "outline-notes.json") == nil)
        #expect(OutlineBackups.date(fromName: ".DS_Store") == nil)
    }

    @Test func copiesOnceAnInterval() throws {
        try withFolder { file, backups in
            #expect(try !backups.backUp(file, always: true, now: now))
            try save("one", to: file, at: now)
            #expect(try backups.backUp(file, always: false, now: now))
            try save("two", to: file, at: now + hour / 2)
            #expect(try !backups.backUp(file, always: false, now: now + hour / 2))
            #expect(try backups.backUp(file, always: true, now: now + hour / 2))
            try save("three", to: file, at: now + 2 * hour)
            #expect(try backups.backUp(file, always: false, now: now + 2 * hour))
            #expect(try !backups.backUp(file, always: true, now: now + 2 * hour))
            let texts = try backups.list().map { try String(contentsOf: $0.url, encoding: .utf8) }
            #expect(texts == ["three", "two", "one"])
        }
    }

    @Test func leavesOtherFilesAlone() throws {
        try withFolder { file, backups in
            try FileManager.default.createDirectory(at: backups.folder, withIntermediateDirectories: true)
            let mine = backups.folder.appending(path: "keep me.json")
            try Data().write(to: mine)
            try save("old", to: file, at: now - 900 * 24 * hour)
            try backups.backUp(file, always: true, now: now)
            try save("new", to: file, at: now)
            try backups.backUp(file, always: true, now: now)
            #expect(backups.list().count == 1)
            #expect(FileManager.default.fileExists(atPath: mine.path))
        }
    }

    @Test func thinsOutWithAge() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        let dates = (0..<(500 * 24)).map { now - Double($0) * hour }
        let kept = OutlineBackups.kept(dates, now: now, calendar: calendar)
        let ages = kept.map { now.timeIntervalSince($0) / (24 * hour) }
        #expect(ages.filter { $0 <= 1 }.count == 25)
        #expect((29...31).contains(ages.filter { $0 > 1 && $0 <= 30 }.count))
        #expect((47...50).contains(ages.filter { $0 > 30 }.count))
        #expect(ages.allSatisfy { $0 <= 365 })
        // Thinning again takes nothing more.
        #expect(OutlineBackups.kept(Array(kept), now: now, calendar: calendar) == kept)
    }

    @Test func keepsNoLongerThanAsked() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        let dates = (0..<(500 * 24)).map { now - Double($0) * hour }
        let kept = OutlineBackups.kept(dates, now: now, keepingDays: 90, calendar: calendar)
        let ages = kept.map { now.timeIntervalSince($0) / (24 * hour) }
        #expect(ages.allSatisfy { $0 <= 90 })
        #expect(ages.contains { $0 > 80 })
        // A month keeps the daily copies and none of the weekly ones.
        let month = OutlineBackups.kept(dates, now: now, keepingDays: 30, calendar: calendar)
        #expect(month.allSatisfy { now.timeIntervalSince($0) <= 30 * 24 * hour })
        #expect(month.isSubset(of: kept))
    }

    @Test func theNewestIsKeptHoweverOld() {
        let old = now - 900 * 24 * hour
        #expect(OutlineBackups.kept([old, old - hour], now: now) == [old])
    }

    @Test func replacingCountsAsAChange() {
        var outline = Outline()
        outline.insert(text: "a")
        let other = Outline(nodes: [OutlineNode(text: "b")])
        let revision = outline.revision
        outline.replace(with: other)
        #expect(outline == other)
        #expect(outline.revision > revision)
    }
}
