import Foundation

/// Reads due dates typed into a task as `@fri`, `@tomorrow`, `@+3d` or `@2027-01-05`.
public enum DueToken {
    public enum Value: Equatable, Sendable {
        case date(Date)
        /// `@none` takes the due date away.
        case clear
    }

    public struct Match: Equatable, Sendable {
        public let value: Value
        /// The token and one space next to it, in UTF-16 units. Removing this
        /// range leaves the rest of the text reading normally.
        public let range: Range<Int>
    }

    private static let weekdays = ["sunday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday"]

    /// What the word after the `@` means, or `nil` if it is not a date.
    /// Dates are the start of their day. A weekday is its next occurrence after today.
    public static func value(of word: String, now: Date = Date(), calendar: Calendar = .current) -> Value? {
        let word = word.lowercased()
        let today = calendar.startOfDay(for: now)
        func day(_ offset: Int) -> Value? {
            calendar.date(byAdding: .day, value: offset, to: today).map(Value.date)
        }

        switch word {
        case "none", "clear":
            return .clear
        case "today", "tod":
            return day(0)
        case "tomorrow", "tom", "tmr":
            return day(1)
        default:
            break
        }

        if word.count >= 3, let index = weekdays.firstIndex(where: { $0.hasPrefix(word) }) {
            let next = calendar.nextDate(
                after: today,
                matching: DateComponents(weekday: index + 1),
                matchingPolicy: .nextTime
            )
            return next.map { .date(calendar.startOfDay(for: $0)) }
        }

        // "+3d", "3d", "+2w"
        let amount = word.hasPrefix("+") ? word.dropFirst() : Substring(word)
        if let unit = amount.last, unit == "d" || unit == "w",
           amount.dropLast().allSatisfy(\.isASCII), let count = Int(amount.dropLast()), count >= 0, count < 10_000 {
            return day(unit == "w" ? count * 7 : count)
        }

        // "2027-01-05"
        let parts = word.split(separator: "-", omittingEmptySubsequences: false)
        if parts.count == 3, parts[0].count == 4,
           let year = Int(parts[0]), let month = Int(parts[1]), let dayOfMonth = Int(parts[2]) {
            let components = DateComponents(year: year, month: month, day: dayOfMonth)
            guard components.isValidDate(in: calendar), let date = calendar.date(from: components) else { return nil }
            return .date(calendar.startOfDay(for: date))
        }
        return nil
    }

    private static let pattern = try? NSRegularExpression(pattern: #"(?<!\S)@([A-Za-z0-9+\-]+)(?=\s|$)"#)

    /// The first due token in `text`. A token must stand on its own and be
    /// followed by a space; one at the very end counts only if `includingAtEnd`,
    /// because the user may still be typing it.
    public static func firstMatch(
        in text: String,
        includingAtEnd: Bool,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> Match? {
        guard let pattern else { return nil }
        let source = text as NSString
        for match in pattern.matches(in: text, range: NSRange(location: 0, length: source.length)) {
            let atEnd = NSMaxRange(match.range) == source.length
            if atEnd, !includingAtEnd { continue }
            guard let value = value(of: source.substring(with: match.range(at: 1)), now: now, calendar: calendar) else {
                continue
            }
            var lower = match.range.location
            var upper = NSMaxRange(match.range)
            if !atEnd {
                upper += 1
            } else if lower > 0 {
                lower -= 1
            }
            return Match(value: value, range: lower..<upper)
        }
        return nil
    }
}

extension Outline {
    /// Takes the first due token out of a task's text and sets its due date.
    /// Returns the UTF-16 range that was removed, or `nil` if nothing changed.
    @discardableResult
    public mutating func applyDueToken(
        in id: UUID,
        includingAtEnd: Bool,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> Range<Int>? {
        guard let node = self[id], node.kind == .task,
              let match = DueToken.firstMatch(
                  in: node.text, includingAtEnd: includingAtEnd, now: now, calendar: calendar
              ) else { return nil }
        let text = node.text as NSString
        let range = NSRange(location: match.range.lowerBound, length: match.range.count)
        setText(text.replacingCharacters(in: range, with: ""), for: id)
        switch match.value {
        case .date(let date): setDueDate(date, for: id)
        case .clear: setDueDate(nil, for: id)
        }
        return match.range
    }
}
