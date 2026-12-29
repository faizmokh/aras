import Foundation
import Testing
@testable import OutlineCore

private func texts(_ outline: Outline, root: UUID? = nil) -> [String] {
    outline.visibleRows(root: root).map { "\($0.depth):\(outline[$0.id]?.text ?? "?")" }
}

@Suite struct FractionalIndexTests {
    @Test func keysStayOrderedUnderRepeatedInsertion() {
        var keys = [FractionalIndex.key(between: nil, and: nil)]
        for _ in 0..<200 {
            keys.insert(FractionalIndex.key(between: nil, and: keys.first), at: 0)
            keys.append(FractionalIndex.key(between: keys.last, and: nil))
            keys.insert(FractionalIndex.key(between: keys[0], and: keys[1]), at: 1)
            let middle = keys.count / 2
            keys.insert(FractionalIndex.key(between: keys[middle - 1], and: keys[middle]), at: middle)
        }
        #expect(keys == keys.sorted())
        #expect(Set(keys).count == keys.count)
    }
}

@Suite struct OutlineTests {
    @Test func taskProgressCountsNestedTasksOnly() {
        var outline = Outline()
        let a = outline.insert(text: "a")
        let done = outline.insert(text: "done", kind: .task, parent: a)
        outline.toggleCompleted(done)
        let group = outline.insert(text: "group", parent: a)
        outline.insert(text: "open", kind: .task, parent: group)
        outline.insert(text: "note", parent: group)

        #expect(outline.taskProgress(under: a) == (1, 2))
        #expect(outline.taskProgress(under: group) == (0, 1))
        #expect(outline.taskProgress(under: done) == (0, 0))
        #expect(outline.childCount(of: a) == 2)
    }

    @Test func insertKeepsOrderAndDepth() {
        var outline = Outline()
        let a = outline.insert(text: "a")
        outline.insert(text: "c")
        outline.insert(text: "b", at: 1)
        outline.insert(text: "a1", parent: a)
        #expect(texts(outline) == ["0:a", "1:a1", "0:b", "0:c"])
    }

    @Test func rebuildingFromNodesKeepsTheTree() {
        var outline = Outline()
        let a = outline.insert(text: "a")
        outline.insert(text: "a2", parent: a)
        outline.insert(text: "a1", parent: a, at: 0)
        outline.insert(text: "b")
        let rebuilt = Outline(nodes: outline.allNodes.shuffled())
        #expect(texts(rebuilt) == texts(outline))
    }

    @Test func indentAndOutdent() {
        var outline = Outline()
        let a = outline.insert(text: "a")
        let b = outline.insert(text: "b")
        outline.insert(text: "c")

        let result1 = outline.indent(a)
        #expect(!result1)
        let result2 = outline.indent(b)
        #expect(result2)
        #expect(texts(outline) == ["0:a", "1:b", "0:c"])

        let result3 = outline.outdent(b)
        #expect(result3)
        #expect(texts(outline) == ["0:a", "0:b", "0:c"])
        let result4 = outline.outdent(b)
        #expect(!result4)
    }

    @Test func outdentKeepsEveryRowOnItsLine() {
        var outline = Outline()
        let a = outline.insert(text: "a")
        outline.insert(text: "a1", parent: a)
        let a2 = outline.insert(text: "a2", parent: a)
        outline.insert(text: "a2x", parent: a2)
        let a3 = outline.insert(text: "a3", parent: a)
        outline.insert(text: "a3x", parent: a3)
        outline.insert(text: "a4", parent: a)
        outline.insert(text: "b")

        let changed = outline.outdent(a2)
        #expect(changed)
        #expect(texts(outline) == ["0:a", "1:a1", "0:a2", "1:a2x", "1:a3", "2:a3x", "1:a4", "0:b"])
    }

    @Test func outdentExpandsACollapsedRowThatTakesInSiblings() {
        var outline = Outline()
        let a = outline.insert(text: "a")
        let a1 = outline.insert(text: "a1", parent: a)
        outline.insert(text: "a1x", parent: a1)
        let a2 = outline.insert(text: "a2", parent: a)
        outline.insert(text: "a2x", parent: a2)
        outline.toggleCollapsed(a1)
        outline.toggleCollapsed(a2)

        // Nothing follows a2, so it has no reason to open.
        outline.outdent(a2)
        #expect(texts(outline) == ["0:a", "1:a1", "0:a2"])
        outline.move(a2, toParent: a)
        outline.outdent(a1)
        #expect(texts(outline) == ["0:a", "0:a1", "1:a1x", "1:a2"])
    }

    @Test func outdentStopsAtTheZoomRoot() {
        var outline = Outline()
        let a = outline.insert(text: "a")
        let child = outline.insert(text: "child", parent: a)
        let result5 = outline.outdent(child, root: a)
        #expect(!result5)
        #expect(outline[child]?.parentID == a)
    }

    @Test func indentExpandsTheNewParent() {
        var outline = Outline()
        let a = outline.insert(text: "a")
        outline.insert(text: "a1", parent: a)
        outline.toggleCollapsed(a)
        let b = outline.insert(text: "b")
        outline.indent(b)
        #expect(texts(outline) == ["0:a", "1:a1", "1:b"])
    }

    @Test func moveUpAndDown() {
        var outline = Outline()
        let a = outline.insert(text: "a")
        outline.insert(text: "b")
        outline.insert(text: "c")
        let result6 = outline.moveUp(a)
        #expect(!result6)
        let result7 = outline.moveDown(a)
        #expect(result7)
        #expect(texts(outline) == ["0:b", "0:a", "0:c"])
        let result8 = outline.moveDown(a)
        #expect(result8)
        let result9 = outline.moveDown(a)
        #expect(!result9)
        let result10 = outline.moveUp(a)
        #expect(result10)
        #expect(texts(outline) == ["0:b", "0:a", "0:c"])
    }

    @Test func moveRefusesCycles() {
        var outline = Outline()
        let a = outline.insert(text: "a")
        let child = outline.insert(text: "child", parent: a)
        let result11 = outline.move(a, toParent: child)
        #expect(!result11)
        let result12 = outline.move(a, toParent: a)
        #expect(!result12)
        #expect(texts(outline) == ["0:a", "1:child"])
    }

    @Test func splitInTheMiddle() {
        var outline = Outline()
        let a = outline.insert(text: "hello world")
        let focus = outline.split(a, atUTF16Offset: 5)
        #expect(focus != a)
        #expect(texts(outline) == ["0:hello", "0: world"])
    }

    @Test func splitAtStartOpensARowAbove() {
        var outline = Outline()
        let a = outline.insert(text: "hello")
        let focus = outline.split(a, atUTF16Offset: 0)
        #expect(focus == a)
        #expect(texts(outline) == ["0:", "0:hello"])
    }

    @Test func splitAtEndOfExpandedParentAddsFirstChild() {
        var outline = Outline()
        let a = outline.insert(text: "a")
        outline.insert(text: "a1", parent: a)
        let focus = outline.split(a, atUTF16Offset: 1)
        #expect(outline[focus]?.parentID == a)
        #expect(texts(outline) == ["0:a", "1:", "1:a1"])
    }

    @Test func mergeJoinsOntoTheRowAbove() {
        var outline = Outline()
        let a = outline.insert(text: "a")
        outline.insert(text: "a1", parent: a)
        let b = outline.insert(text: "b")
        let result = outline.mergeWithPrevious(b)
        #expect(result?.utf16Offset == 2)
        #expect(texts(outline) == ["0:a", "1:a1b"])
        let refused = outline.mergeWithPrevious(a)
        #expect(refused == nil)
    }

    @Test func deleteRemovesTheSubtree() {
        var outline = Outline()
        let a = outline.insert(text: "a")
        let child = outline.insert(text: "child", parent: a)
        outline.insert(text: "b")
        outline.delete(a)
        #expect(outline[child] == nil)
        #expect(texts(outline) == ["0:b"])
    }

    @Test func completionAndCollapse() {
        var outline = Outline()
        let a = outline.insert(text: "a")
        outline.insert(text: "a1", parent: a)
        outline.toggleCompleted(a)
        #expect(outline[a]?.isCompleted == true)
        outline.toggleCollapsed(a)
        #expect(texts(outline) == ["0:a"])
        #expect(texts(outline, root: a) == ["0:a1"])
    }
}

@Suite struct InlineMarkdownTests {
    @Test func plainTextDropsMarkersOnly() {
        #expect(InlineMarkdown.plainText("a **b _c_** `*d*` [e](http://x.y) #tag 🎉 2 * 3") == "a b c *d* e #tag 🎉 2 * 3")
    }

    @Test func findsStyles() {
        let spans = InlineMarkdown.spans(in: "**b** *i* `c` ~~s~~ [t](https://example.com)")
        #expect(spans.map(\.style) == [.bold, .italic, .code, .strikethrough, .link])
        #expect(spans[0].range == NSRange(location: 0, length: 5))
        #expect(spans[0].content == NSRange(location: 2, length: 1))
    }

    @Test func ignoresMarkersInsideCodeAndLooseAsterisks() {
        #expect(InlineMarkdown.spans(in: "`**x**`").map(\.style) == [.code])
        #expect(InlineMarkdown.spans(in: "2 * 3 * 4").isEmpty)
        #expect(InlineMarkdown.spans(in: "snake_case_name").isEmpty)
    }
}

@Suite struct OutlinePasteTests {
    @Test func parsesIndentationMarkersAndTasks() {
        let items = OutlinePaste.parse("- one\n  - [x] two\n      * three\n\n  2. four\n[ ] five\r\nsix  ")
        #expect(items.map(\.text) == ["one", "two", "three", "four", "five", "six"])
        #expect(items.map(\.depth) == [0, 1, 2, 1, 0, 0])
        #expect(items.map(\.kind) == [.bullet, .task, .bullet, .bullet, .task, .bullet])
        #expect(items.map(\.isCompleted) == [false, true, false, false, false, false])
    }

    @Test func firstLineIsAlwaysTopLevel() {
        let items = OutlinePaste.parse("    deep\nshallow\n\tchild")
        #expect(items.map(\.depth) == [0, 0, 1])
        #expect(OutlinePaste.parse("**bold** stays").first?.text == "**bold** stays")
    }

    @Test func pasteIntoTheMiddleOfARow() {
        var outline = Outline()
        let a = outline.insert(text: "hello world")
        outline.insert(text: "after")
        let caret = outline.paste("one\n\ttwo\nthree", into: a, replacingUTF16Range: 5..<6)
        #expect(texts(outline) == ["0:helloone", "1:two", "0:threeworld", "0:after"])
        #expect(caret?.utf16Offset == 5)
        #expect(outline[caret!.id]?.text == "threeworld")
    }

    @Test func pasteIntoAnEmptyRowAdoptsTheFirstLine() {
        var outline = Outline()
        let parent = outline.insert(text: "parent")
        let empty = outline.insert(parent: parent)
        outline.paste("- [x] done\n- [ ] todo", into: empty, replacingUTF16Range: 0..<0)
        #expect(texts(outline) == ["0:parent", "1:done", "1:todo"])
        #expect(outline[empty]?.kind == .task)
        #expect(outline[empty]?.isCompleted == true)
        #expect(outline.children(of: parent).last?.isCompleted == false)
    }

    @Test func pasteOfBlankLinesDoesNothing() {
        var outline = Outline()
        let a = outline.insert(text: "a")
        let before = outline
        let result = outline.paste("\n  \n", into: a, replacingUTF16Range: 0..<0)
        #expect(result == nil)
        #expect(outline == before)
    }
}

@Suite struct EmptyRowTests {
    @Test func returnInEmptyTaskMakesItABullet() {
        var outline = Outline()
        let parent = outline.insert(text: "parent")
        let task = outline.insert(kind: .task, parent: parent)
        outline.toggleCompleted(task)
        let result1 = outline.exitEmptyRow(task)
        #expect(result1)
        #expect(outline[task]?.kind == .bullet)
        #expect(outline[task]?.isCompleted == false)
        #expect(texts(outline) == ["0:parent", "1:"])
    }

    @Test func returnInEmptyNestedBulletOutdentsIt() {
        var outline = Outline()
        let parent = outline.insert(text: "parent")
        outline.insert(text: "child", parent: parent)
        let empty = outline.insert(parent: parent)
        let result2 = outline.exitEmptyRow(empty)
        #expect(result2)
        #expect(texts(outline) == ["0:parent", "1:child", "0:"])
    }

    @Test func returnInEmptyRowStaysInsideTheZoomRoot() {
        var outline = Outline()
        let root = outline.insert(text: "root")
        let empty = outline.insert(parent: root)
        let result3 = outline.exitEmptyRow(empty, root: root)
        #expect(!result3)
        #expect(texts(outline) == ["0:root", "1:"])
    }

    @Test func rowsWithTextOrChildrenAreLeftAlone() {
        var outline = Outline()
        let parent = outline.insert(text: "parent")
        let filled = outline.insert(text: "text", kind: .task, parent: parent)
        let holder = outline.insert(parent: parent)
        outline.insert(text: "kept", parent: holder)
        let result4 = outline.exitEmptyRow(filled)
        #expect(!result4)
        let result5 = outline.exitEmptyRow(holder)
        #expect(!result5)
        #expect(outline[filled]?.kind == .task)
        #expect(texts(outline) == ["0:parent", "1:text", "1:", "2:kept"])
    }

    @Test func makeBulletIgnoresBullets() {
        var outline = Outline()
        let bullet = outline.insert(text: "a")
        let result6 = outline.makeBullet(bullet)
        #expect(!result6)
    }
}

@Suite struct DueTokenTests {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    /// Friday 25 December 2026, mid-afternoon.
    private var now: Date { day(2026, 12, 25).addingTimeInterval(15 * 3600) }

    private func day(_ year: Int, _ month: Int, _ day: Int) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day))!
    }

    private func value(_ word: String) -> DueToken.Value? {
        DueToken.value(of: word, now: now, calendar: calendar)
    }

    @Test func readsRelativeDays() {
        #expect(value("today") == .date(day(2026, 12, 25)))
        #expect(value("Tomorrow") == .date(day(2026, 12, 26)))
        #expect(value("+3d") == .date(day(2026, 12, 28)))
        #expect(value("2w") == .date(day(2027, 1, 8)))
        #expect(value("none") == .clear)
    }

    @Test func weekdayIsItsNextOccurrenceAfterToday() {
        #expect(value("sat") == .date(day(2026, 12, 26)))
        #expect(value("monday") == .date(day(2026, 12, 28)))
        #expect(value("fri") == .date(day(2027, 1, 1)))
    }

    @Test func readsIsoDatesAndRejectsBadOnes() {
        #expect(value("2027-01-05") == .date(day(2027, 1, 5)))
        #expect(value("2027-02-30") == nil)
        #expect(value("faiz") == nil)
        #expect(value("su") == nil)
    }

    @Test func tokenNeedsATrailingSpaceWhileTyping() {
        var outline = Outline()
        let task = outline.insert(text: "Buy milk @sat", kind: .task)
        let early = outline.applyDueToken(in: task, includingAtEnd: false, now: now, calendar: calendar)
        #expect(early == nil)

        outline.setText("Buy milk @sat ", for: task)
        let removed = outline.applyDueToken(in: task, includingAtEnd: false, now: now, calendar: calendar)
        #expect(removed == 9..<14)
        #expect(outline[task]?.text == "Buy milk ")
        #expect(outline[task]?.dueDate == day(2026, 12, 26))
    }

    @Test func tokenAtTheEndCountsOnReturn() {
        var outline = Outline()
        let task = outline.insert(text: "Buy milk @tomorrow", kind: .task)
        let removed = outline.applyDueToken(in: task, includingAtEnd: true, now: now, calendar: calendar)
        #expect(removed == 8..<18)
        #expect(outline[task]?.text == "Buy milk")
        #expect(outline[task]?.dueDate == day(2026, 12, 26))
    }

    @Test func tokenInTheMiddleLeavesOneSpace() {
        var outline = Outline()
        let task = outline.insert(text: "Call @mon about rent", kind: .task)
        outline.applyDueToken(in: task, includingAtEnd: false, now: now, calendar: calendar)
        #expect(outline[task]?.text == "Call about rent")
    }

    @Test func noneClearsTheDate() {
        var outline = Outline()
        let task = outline.insert(text: "Pay @none ", kind: .task)
        outline.setDueDate(day(2027, 1, 1), for: task)
        outline.applyDueToken(in: task, includingAtEnd: false, now: now, calendar: calendar)
        #expect(outline[task]?.dueDate == nil)
        #expect(outline[task]?.text == "Pay ")
    }

    @Test func bulletsEmailsCodeAndUnknownWordsAreLeftAlone() {
        var outline = Outline()
        let bullet = outline.insert(text: "Plan @fri ")
        let task = outline.insert(text: "Mail a@fri and `@fri` and @faiz ok", kind: .task)
        let before = outline
        outline.applyDueToken(in: bullet, includingAtEnd: true, now: now, calendar: calendar)
        outline.applyDueToken(in: task, includingAtEnd: true, now: now, calendar: calendar)
        #expect(outline == before)
    }
}

@Suite struct SearchTests {
    private func sample() -> (Outline, work: UUID, rent: UUID) {
        var outline = Outline()
        let work = outline.insert(text: "Work")
        let project = outline.insert(text: "Project Café", parent: work)
        outline.insert(text: "Email the client", parent: project)
        outline.insert(text: "Write report", parent: project)
        outline.toggleCollapsed(project)
        let home = outline.insert(text: "Home")
        let rent = outline.insert(text: "Pay rent", parent: home)
        return (outline, work, rent)
    }

    @Test func matchesKeepTheirAncestorsAndLookInsideCollapsedRows() {
        let (outline, _, _) = sample()
        let rows = outline.visibleRows(matching: OutlineSearch("report"))
        #expect(rows.map { "\($0.depth):\(outline[$0.id]?.text ?? "?")" } == ["0:Work", "1:Project Café", "2:Write report"])
        #expect(outline.matchCount(matching: OutlineSearch("report")) == 1)
    }

    @Test func firstMatchesComeInOutlineOrderAndStopAtTheLimit() {
        let (outline, _, rent) = sample()
        let all = outline.firstMatches(matching: OutlineSearch("e"), limit: 10)
        #expect(all.count == 5)
        #expect(all.last == rent)
        #expect(outline.firstMatches(matching: OutlineSearch("e"), limit: 2) == Array(all.prefix(2)))
        #expect(outline.firstMatches(matching: OutlineSearch(""), limit: 10).isEmpty)
    }

    @Test func everyWordMustAppearIgnoringCaseAndAccents() {
        let (outline, _, _) = sample()
        #expect(outline.matchCount(matching: OutlineSearch("cafe PROJECT")) == 1)
        #expect(outline.matchCount(matching: OutlineSearch("cafe rent")) == 0)
        #expect(outline.matchCount(matching: OutlineSearch("e")) == 5)
    }

    @Test func searchStaysInsideTheZoomRoot() {
        let (outline, work, _) = sample()
        #expect(outline.matchCount(root: work, matching: OutlineSearch("rent")) == 0)
        #expect(outline.visibleRows(root: work, matching: OutlineSearch("client")).map(\.depth) == [0, 1])
    }

    @Test func keptRowsShowWithoutMatching() {
        let (outline, _, rent) = sample()
        let rows = outline.visibleRows(matching: OutlineSearch("report"), keeping: [rent])
        #expect(rows.count == 5)
        #expect(rows.last?.id == rent)
    }

    @Test func rangesFindEveryOccurrence() {
        let search = OutlineSearch("re café")
        #expect(search.ranges(in: "Report: reopen Cafe") == [
            NSRange(location: 0, length: 2), NSRange(location: 8, length: 2), NSRange(location: 15, length: 4),
        ])
        #expect(OutlineSearch("  ").isEmpty)
        #expect(!OutlineSearch("").matches("anything"))
    }
}

@Suite struct TagTests {
    private func names(_ text: String) -> [String] {
        OutlineTags.tags(in: text).map(\.name)
    }

    @Test func findsTagsAndTheirRanges() {
        let tags = OutlineTags.tags(in: "Ship #work/client-a today #Café")
        #expect(tags.map(\.name) == ["work/client-a", "Café"])
        #expect(tags.first?.range == NSRange(location: 5, length: 14))
    }

    @Test func leavesNumbersCodeLinksAndMidWordHashesAlone() {
        #expect(names("Fix #12 and `#code` and a#b and ##x") == [])
        #expect(names("See [docs](https://x.io/#top) and [#title](https://x.io)") == [])
        #expect(names("(#home) #2026plan") == ["home", "2026plan"])
    }

    @Test func tagSearchMatchesWholeTagsAndNestedOnes() {
        let search = OutlineSearch("#WORK")
        #expect(search.matches("do it #work"))
        #expect(search.matches("do it #work/client"))
        #expect(!search.matches("gym #workout"))
        #expect(!search.matches("work without a tag"))
        #expect(OutlineSearch("#work client").matches("call client #Work"))
        #expect(search.ranges(in: "a #work b #workout #work/x") == [
            NSRange(location: 2, length: 5), NSRange(location: 19, length: 7),
        ])
    }

    @Test func countsRowsPerTagMostUsedFirst() {
        var outline = Outline()
        let a = outline.insert(text: "One #Home #home")
        outline.insert(text: "Two #work", parent: a)
        outline.insert(text: "Three #home #errand")
        let counts = outline.tagCounts()
        #expect(counts.map(\.name) == ["Home", "errand", "work"])
        #expect(counts.map(\.count) == [2, 1, 1])
        #expect(outline.tagCounts(root: a).map(\.name) == ["work"])
    }

    @Test func completionsFinishWhatWasTyped() {
        let names = ["work", "Workout", "work/client", "home", "WORK"]
        #expect(OutlineTags.completions(for: "wo", among: names) == ["work", "Workout", "work/client"])
        #expect(OutlineTags.completions(for: "Work", among: names) == ["Workout", "work/client"])
        #expect(OutlineTags.completions(for: "", among: names, limit: 2) == ["work", "Workout"])
        #expect(OutlineTags.completions(for: "x", among: names) == [])
    }
}

@Suite struct DueTasksTests {
    private let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()

    private func day(_ offset: Int) -> Date {
        let noon = calendar.date(from: DateComponents(year: 2026, month: 12, day: 25, hour: 12))!
        return calendar.startOfDay(for: calendar.date(byAdding: .day, value: offset, to: noon)!)
    }

    private var now: Date { day(0).addingTimeInterval(12 * 3600) }

    @Test func listsOverdueOldestFirstThenTodayInOutlineOrder() {
        var outline = Outline()
        let work = outline.insert(text: "Work")
        let client = outline.insert(text: "Client", parent: work)
        let invoice = outline.insert(text: "Invoice", kind: .task, parent: client)
        let review = outline.insert(text: "Review", kind: .task, parent: client)
        let later = outline.insert(text: "Later", kind: .task, parent: work)
        let passport = outline.insert(text: "Passport", kind: .task)
        let undated = outline.insert(text: "Undated", kind: .task)
        let note = outline.insert(text: "Not a task")
        outline.setDueDate(day(-2), for: invoice)
        outline.setDueDate(day(0), for: review)
        outline.setDueDate(day(1), for: later)
        outline.setDueDate(day(-4), for: passport)
        outline.setDueDate(day(0), for: note)
        // A collapsed parent does not hide what is due.
        outline.toggleCollapsed(work)

        let due = outline.dueTasks(now: now, calendar: calendar)
        #expect(due.overdue == [passport, invoice])
        #expect(due.today == [review])
        #expect(!due.all.contains(undated))
        #expect(outline.breadcrumb(of: invoice) == ["Work", "Client"])
        #expect(outline.breadcrumb(of: passport) == [])
    }

    @Test func keepsRowsThatWereCompletedOrRescheduled() {
        var outline = Outline()
        let done = outline.insert(text: "Done", kind: .task)
        let moved = outline.insert(text: "Moved", kind: .task)
        let cleared = outline.insert(text: "Cleared", kind: .task)
        outline.setDueDate(day(-1), for: done)
        outline.setDueDate(day(0), for: moved)
        outline.setDueDate(day(0), for: cleared)
        let kept = Set(outline.dueTasks(now: now, calendar: calendar).all)

        outline.toggleCompleted(done)
        outline.setDueDate(day(3), for: moved)
        outline.setDueDate(nil, for: cleared)
        #expect(outline.dueTasks(now: now, calendar: calendar).isEmpty)

        let due = outline.dueTasks(now: now, calendar: calendar, keeping: kept)
        #expect(due.overdue == [done])
        #expect(due.today == [moved, cleared])

        outline.delete(done)
        #expect(outline.dueTasks(now: now, calendar: calendar, keeping: kept).overdue.isEmpty)
    }
}

@Suite struct SearchIndexTests {
    /// The search as it was before rows kept their text ready for it.
    private func plainMatch(_ text: String, _ query: String) -> Bool {
        let terms = query.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !terms.isEmpty else { return false }
        return terms.allSatisfy { term in
            if term.hasPrefix("#"), term.count > 1 {
                return OutlineTags.tags(in: text).contains { OutlineTags.tag($0.name, isUnder: String(term.dropFirst())) }
            }
            return text.range(of: term, options: [.caseInsensitive, .diacriticInsensitive]) != nil
        }
    }

    @Test func matchesWhatThePlainSearchMatches() {
        let texts = [
            "Plan the week", "plan", "PLANNING", "Café crème", "cafe creme", "Cafe\u{301} decomposed",
            "naïve résumé", "Ünïcödé", "日本語のメモ", "한글 메모", "emoji 🎉 party", "#work call", "#Work/Client email",
            "#workout", "see `#code` here", "[link](http://x#frag)", "a#b", "#café", "#Cafe/menu", "", "x",
            "İstanbul", "ǅ title case", "ｆｕｌｌ width", "tab\tseparated", "#1 not a tag", "mixed #home and #work",
        ]
        let queries = [
            "plan", "PLAN", "cafe", "café", "creme", "resume", "unicode", "日本", "メモ", "한글", "🎉", "#work",
            "#WORK", "#work/client", "#client", "#cafe", "#café", "#home #work", "plan week", "week plan",
            "#", "a#b", "code", "frag", "istanbul", "x", "zzz", "#1", "full", "tab", "e", "é",
        ]
        for text in texts {
            for query in queries {
                #expect(
                    OutlineSearch(query).matches(text) == plainMatch(text, query),
                    "\(query) in \(text)"
                )
            }
        }
    }

    @Test func onePassGivesTheRowsAndTheCount() {
        var outline = Outline()
        let a = outline.insert(text: "Plan")
        let a1 = outline.insert(text: "nothing", parent: a)
        outline.insert(text: "replan it", parent: a1)
        let b = outline.insert(text: "other")
        outline.insert(text: "also other", parent: b)
        outline.toggleCollapsed(a)

        let search = OutlineSearch("plan")
        let found = outline.search(matching: search)
        #expect(found.rows.map { "\($0.depth):\(outline[$0.id]?.text ?? "?")" } == ["0:Plan", "1:nothing", "2:replan it"])
        #expect(found.matchCount == 2)
        #expect(outline.matchCount(matching: search) == 2)
        #expect(outline.visibleRows(matching: search) == found.rows)

        let kept = outline.search(matching: search, keeping: [b])
        #expect(kept.rows.count == 4)
        #expect(kept.matchCount == 2)
        #expect(outline.search(root: b, matching: search).rows.isEmpty)
    }

    @Test func followsEveryChangeOfText() {
        var outline = Outline()
        let a = outline.insert(text: "alpha #one")
        let b = outline.insert(text: "beta")
        #expect(outline.matchCount(matching: OutlineSearch("alpha")) == 1)

        outline.setText("gamma #two", for: a)
        #expect(outline.matchCount(matching: OutlineSearch("alpha")) == 0)
        #expect(outline.matchCount(matching: OutlineSearch("#two")) == 1)
        #expect(outline.tagCounts().map(\.name) == ["two"])

        let tail = outline.split(b, atUTF16Offset: 2)
        #expect(outline.matchCount(matching: OutlineSearch("ta")) == 1)
        #expect(outline[tail]?.text == "ta")

        _ = outline.mergeWithPrevious(tail)
        #expect(outline.matchCount(matching: OutlineSearch("beta")) == 1)

        _ = outline.paste(" one #three\ntwo #three", into: b, replacingUTF16Range: 4..<4)
        #expect(outline.tagCounts().first?.name == "three")
        #expect(outline.tagCounts().first?.count == 2)

        outline.delete(a)
        #expect(outline.matchCount(matching: OutlineSearch("#two")) == 0)

        let rebuilt = Outline(nodes: outline.allNodes)
        #expect(rebuilt.matchCount(matching: OutlineSearch("#three")) == 2)
    }
}

@Suite struct OutlineStorageTests {
    /// A small generator with a seed, so a failure can be run again.
    private struct Generator: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return state >> 11 | state << 53
        }
    }

    /// Every way of reading the outline has to agree with one built afresh
    /// from its nodes, whatever edits came before.
    private func check(_ outline: Outline, _ step: String) {
        let rebuilt = Outline(nodes: outline.allNodes)
        #expect(rebuilt == outline, "\(step): equality")
        #expect(rebuilt.visibleRows() == outline.visibleRows(), "\(step): rows")
        let nodes = outline.allNodes
        #expect(Set(nodes.map(\.id)).count == nodes.count, "\(step): ids")
        for node in nodes {
            #expect(outline[node.id] == node, "\(step): lookup")
            #expect(outline.children(of: node.id).allSatisfy { $0.parentID == node.id }, "\(step): parents")
            if let parent = node.parentID {
                #expect(outline.children(of: parent).contains { $0.id == node.id }, "\(step): listed")
            }
            let below = outline.children(of: node.id)
            #expect(below.map(\.sortKey) == below.map(\.sortKey).sorted(), "\(step): order")
        }
        let search = OutlineSearch("b")
        let matching = nodes.filter { $0.text.contains("b") }.count
        #expect(outline.matchCount(matching: search) == matching, "\(step): search")
        #expect(outline.search(matching: search).matchCount == matching, "\(step): search rows")
        let tasks = nodes.filter { $0.kind == .task }
        let done = tasks.filter(\.isCompleted).count
        let counted = outline.children(of: nil).reduce(into: (0, 0)) { sum, node in
            let under = outline.taskProgress(under: node.id)
            sum.0 += under.completed + (node.kind == .task && node.isCompleted ? 1 : 0)
            sum.1 += under.total + (node.kind == .task ? 1 : 0)
        }
        #expect(counted == (done, tasks.count), "\(step): tasks")
    }

    @Test(arguments: [1, 2, 3, 4, 5] as [UInt64])
    func staysConsistentUnderRandomEdits(seed: UInt64) {
        var random = Generator(state: seed)
        var outline = Outline()
        for _ in 0..<6 { outline.insert(text: "a") }

        for step in 0..<400 {
            let nodes = outline.allNodes
            guard let node = nodes.randomElement(using: &random) else {
                outline.insert(text: "a")
                continue
            }
            let other = nodes.randomElement(using: &random)!
            let action = Int.random(in: 0..<14, using: &random)
            switch action {
            case 0: outline.insert(text: ["a", "b", "ab #t"].randomElement(using: &random)!, kind: .task, parent: node.id)
            case 1: outline.insert(text: "b", parent: node.parentID, at: Int.random(in: 0..<3, using: &random))
            case 2: outline.setText(["a", "b", "ba #t/u", ""].randomElement(using: &random)!, for: node.id)
            case 3: outline.indent(node.id)
            case 4: outline.outdent(node.id)
            case 5: outline.moveUp(node.id)
            case 6: outline.moveDown(node.id)
            case 7: outline.move(node.id, toParent: other.id, at: Int.random(in: 0..<3, using: &random))
            case 8: outline.toggleCollapsed(node.id)
            case 9: outline.toggleCompleted(node.id)
            case 10: _ = outline.split(node.id, atUTF16Offset: Int.random(in: 0..<3, using: &random))
            case 11: _ = outline.mergeWithPrevious(node.id)
            case 12: if nodes.count > 4 { outline.delete(node.id) }
            default: outline.setKind(.task, for: node.id)
            }
            check(outline, "seed \(seed) step \(step) action \(action)")
        }
        #expect(!outline.isEmpty)
    }

    @Test func aCopyKeptForUndoIsNotChangedByLaterEdits() {
        var outline = Outline()
        let a = outline.insert(text: "a")
        let b = outline.insert(text: "b", parent: a)
        let before = outline
        let rows = before.visibleRows()

        outline.setText("changed", for: a)
        outline.delete(b)
        let c = outline.insert(text: "c")
        outline.toggleCompleted(c)

        #expect(before[a]?.text == "a")
        #expect(before[b]?.text == "b")
        #expect(before[c] == nil)
        #expect(before.visibleRows() == rows)
        #expect(before.matchCount(matching: OutlineSearch("b")) == 1)
        #expect(outline.matchCount(matching: OutlineSearch("b")) == 0)
    }

    @Test func nodesWithAMissingParentOrARepeatedIdStayReachable() {
        let lost = OutlineNode(parentID: UUID(), sortKey: "V", text: "lost")
        let twice = UUID()
        let outline = Outline(nodes: [
            lost,
            OutlineNode(id: twice, sortKey: "a", text: "first"),
            OutlineNode(id: twice, sortKey: "b", text: "second"),
        ])
        #expect(outline.visibleRows().map { outline[$0.id]?.text } == ["lost", "second"])
        #expect(outline[lost.id]?.parentID == nil)
        #expect(outline.allNodes.count == 2)
    }
}

@Suite struct OutlineFileTests {
    private static let awkward = [
        "plain", "", "quote \" and \\ backslash / slash", "line\nbreak\ttab\rreturn",
        "control \u{01}\u{1F}\u{08}\u{0C}", "café 日本語 👍🏽 #tag", "\u{2028}\u{FEFF}é",
    ]

    private func sampleOutline() -> Outline {
        var nodes: [OutlineNode] = []
        for (index, text) in Self.awkward.enumerated() {
            let date = Date(timeIntervalSinceReferenceDate: 812345678.125 + Double(index) / 3)
            nodes.append(OutlineNode(
                parentID: index % 3 == 0 ? nil : nodes[index - 1].id,
                sortKey: "a\(index)", text: text, note: text + text,
                kind: index % 2 == 0 ? .task : .bullet, isCollapsed: index % 3 == 0,
                completedAt: index % 4 == 0 ? date : nil, dueDate: index % 2 == 0 ? date : nil,
                createdAt: date, modifiedAt: Date()
            ))
        }
        return Outline(nodes: nodes)
    }

    @Test func readsBackWhatItWrites() throws {
        let outline = sampleOutline()
        let nodes = try OutlineFile.nodes(from: OutlineFile.data(for: outline))
        #expect(nodes.count == outline.count)
        #expect(Outline(nodes: nodes) == outline)
        #expect(Set(nodes) == Set(outline.allNodes))
    }

    @Test func agreesWithTheGeneralCoders() throws {
        let outline = sampleOutline()
        let decoded = try JSONDecoder().decode([OutlineNode].self, from: OutlineFile.data(for: outline))
        #expect(Set(decoded) == Set(outline.allNodes))

        for formatting in [[], [.prettyPrinted, .sortedKeys]] as [JSONEncoder.OutputFormatting] {
            let encoder = JSONEncoder()
            encoder.outputFormatting = formatting
            let nodes = try OutlineFile.nodes(from: encoder.encode(outline.allNodes))
            #expect(Set(nodes) == Set(outline.allNodes))
        }
    }

    @Test func writesParentsBeforeChildrenInOrder() throws {
        var outline = Outline()
        let b = outline.insert(text: "b")
        let a = outline.insert(text: "a", at: 0)
        outline.insert(text: "b1", parent: b)
        outline.insert(text: "a1", parent: a)
        let nodes = try OutlineFile.nodes(from: OutlineFile.data(for: outline))
        #expect(nodes.map(\.text) == ["a", "a1", "b", "b1"])
    }

    @Test func readsEscapesAndEmptyFiles() throws {
        #expect(try OutlineFile.nodes(from: Data("[]".utf8)).isEmpty)
        #expect(try OutlineFile.nodes(from: Data(" [ ] \n".utf8)).isEmpty)
        let json = #"""
        [{"id":"e6ac025a-90b0-4f35-9c5f-e1a95ecd66b2","parentID":null,"sortKey":"a","text":"\u00e9\ud83d\udc4d\/\b\f","note":"",
          "kind":"task","isCollapsed":true,"completedAt":null,"dueDate":8e8,"createdAt":1,"modifiedAt":-2.5}]
        """#
        let node = try #require(try OutlineFile.nodes(from: Data(json.utf8)).first)
        #expect(node == (try JSONDecoder().decode([OutlineNode].self, from: Data(json.utf8)))[0])
        #expect(node.text == "é👍/\u{08}\u{0C}")
        #expect(node.dueDate == Date(timeIntervalSinceReferenceDate: 800_000_000))
    }

    @Test func leavesOtherFilesToTheGeneralDecoder() throws {
        let node = #""id":"E6AC025A-90B0-4F35-9C5F-E1A95ECD66B2","sortKey":"a","text":"t","note":"","kind":"bullet","isCollapsed":false,"createdAt":1,"modifiedAt":1"#
        // A key from some later version is passed over, as it always was.
        #expect(try OutlineFile.nodes(from: Data("[{\(node),\"colour\":{\"a\":[1,2]}}]".utf8)).count == 1)
        for broken in [
            "", "[", "[{\(node)}", "[{\(node)}] x", "{\(node)}",
            "[{\(node.replacingOccurrences(of: "bullet", with: "heading"))}]",
            "[{\(node.replacingOccurrences(of: #""note":"","#, with: ""))}]",
            "[{\(node.replacingOccurrences(of: "E6AC025A", with: "E6AC025G"))}]",
            "[{\(node.replacingOccurrences(of: #""t""#, with: #""\ud83d""#))}]",
        ] {
            #expect(throws: (any Error).self, "\(broken)") { try OutlineFile.nodes(from: Data(broken.utf8)) }
        }
    }

    @Test func keepsNodesThatHangFromNothing() throws {
        let a = UUID(), b = UUID()
        let outline = Outline(nodes: [
            OutlineNode(id: a, parentID: b, sortKey: "a", text: "a"),
            OutlineNode(id: b, parentID: a, sortKey: "a", text: "b"),
            OutlineNode(sortKey: "a", text: "c"),
        ])
        #expect(try OutlineFile.nodes(from: OutlineFile.data(for: outline)).count == 3)
    }

    @Test func ordersSiblingsThatShareASortKeyById() {
        let ids = (0..<20).map { _ in UUID() }
        let nodes = ids.map { OutlineNode(id: $0, sortKey: "a", text: $0.uuidString) }
        #expect(Outline(nodes: nodes).children(of: nil).map(\.id) == ids.sorted { $0.uuidString < $1.uuidString })
    }
}
