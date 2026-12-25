import Foundation

/// The tasks of the Today view: one flat list in two groups.
public struct DueTasks: Equatable, Sendable {
    /// Due before today, the longest overdue first.
    public var overdue: [UUID]
    /// Due today, in outline order.
    public var today: [UUID]

    public var all: [UUID] { overdue + today }
    public var isEmpty: Bool { overdue.isEmpty && today.isEmpty }
}

extension Outline {
    /// Every open task due today or earlier, wherever it sits in the outline,
    /// collapsed or not. Rows in `keeping` stay listed although they were
    /// completed or given another date, so a row never vanishes while the list
    /// is open.
    public func dueTasks(
        now: Date = Date(),
        calendar: Calendar = .current,
        keeping: Set<UUID> = []
    ) -> DueTasks {
        let startOfToday = calendar.startOfDay(for: now)
        let startOfTomorrow = calendar.date(byAdding: .day, value: 1, to: startOfToday) ?? startOfToday
        var overdue: [OutlineNode] = []
        var today: [UUID] = []

        func walk(_ parent: UUID?) {
            for node in children(of: parent) {
                let isDue = node.kind == .task && !node.isCompleted
                    && node.dueDate.map { $0 < startOfTomorrow } == true
                if isDue || keeping.contains(node.id) {
                    if let due = node.dueDate, due < startOfToday {
                        overdue.append(node)
                    } else {
                        today.append(node.id)
                    }
                }
                walk(node.id)
            }
        }
        walk(nil)

        // The sort is stable, so tasks due on the same day keep outline order.
        let sorted = overdue.enumerated().sorted { a, b in
            let (first, second) = (a.element.dueDate ?? now, b.element.dueDate ?? now)
            return first == second ? a.offset < b.offset : first < second
        }
        return DueTasks(overdue: sorted.map(\.element.id), today: today)
    }

    /// The titles of a node's ancestors, outermost first, for a breadcrumb.
    public func breadcrumb(of id: UUID) -> [String] {
        ancestors(of: id).map { $0.text.isEmpty ? "Untitled" : $0.text }
    }
}
