import Foundation

/// What a task looks like as an Apple Reminder, and the one rule for reading
/// anything back. Pure, so the decisions `RemindersSyncService` makes can be
/// tested without EventKit or a permission prompt.
struct ReminderContent: Equatable {
    var title: String
    var notes: String
    /// Date-only for a task with a day and no time; date and time for one with
    /// a block on the grid.
    var due: DateComponents?
    /// EventKit's scale: 0 none, 1 high, 5 medium, 9 low.
    var priority: Int
    var isCompleted: Bool
    var url: URL
}

/// A reminder typed into the list by hand, as the task it should become.
struct CapturedReminder: Equatable {
    var title: String
    var notes: String
    var priority: Priority
    /// The day, when the reminder had a date and no time.
    var dueDay: Date?
    /// The start of a block, when it had a time too. The block's length is
    /// the default estimate; Reminders has nowhere to say how long.
    var scheduledAt: Date?
}

enum ReminderMirror {

    /// Tasks finished in Cadence stay in the list, ticked, for this long — so
    /// checking something off here shows up as a tick on the phone rather than
    /// the reminder vanishing. Older ones are removed.
    static let completedKeptDays = 7

    static let footer = "Managed by Cadence. Ticking this off completes the task; "
        + "any other change here is overwritten on the next sync."

    /// The link back into the app, and the reminder's identity: it survives
    /// iCloud round trips that can reissue a reminder's identifier.
    static func url(for taskID: String) -> URL {
        var components = URLComponents()
        components.scheme = "cadence"
        components.host = "show"
        components.queryItems = [URLQueryItem(name: "id", value: taskID)]
        return components.url!
    }

    static func taskID(from url: URL?) -> String? {
        guard let url, case .show(let id) = URLCommand(url) else { return nil }
        return id
    }

    static func content(
        for todo: Todo,
        project: Project?,
        block: TimeBlock?,
        calendar: Calendar = .current
    ) -> ReminderContent {
        var lines: [String] = []
        if let project { lines.append("Project: \(project.name)") }
        if !todo.notes.isEmpty { lines.append(todo.notes) }
        if !lines.isEmpty { lines.append("") }
        lines.append(footer)

        return ReminderContent(
            title: todo.title,
            notes: lines.joined(separator: "\n"),
            due: due(for: todo, block: block, calendar: calendar),
            priority: priority(todo.priority),
            isCompleted: todo.status == .done,
            url: url(for: todo.id)
        )
    }

    static func due(for todo: Todo, block: TimeBlock?, calendar: Calendar) -> DateComponents? {
        if let block, !block.isAllDay {
            return calendar.dateComponents([.year, .month, .day, .hour, .minute], from: block.startAt)
        }
        if let day = block?.startAt ?? todo.dueAt {
            return calendar.dateComponents([.year, .month, .day], from: day)
        }
        return nil
    }

    static func priority(_ priority: Priority) -> Int {
        switch priority {
        case .none: 0
        case .high: 1
        case .medium: 5
        case .low: 9
        }
    }

    /// EventKit's 1–9 back onto Cadence's three, the way Reminders reads them:
    /// 1–4 high, 5 medium, 6–9 low.
    static func priority(fromEventKit value: Int) -> Priority {
        switch value {
        case 1...4: .high
        case 5: .medium
        case 6...9: .low
        default: .none
        }
    }

    /// The task a hand-typed reminder should become. Nil for one with no
    /// title — Reminders leaves an empty row behind when you tap the list
    /// and then tap away.
    static func captured(
        title: String?,
        notes: String?,
        due: DateComponents?,
        priority: Int,
        calendar: Calendar = .current
    ) -> CapturedReminder? {
        let title = (title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return nil }

        var dueDay: Date?
        var scheduledAt: Date?
        if let due, let year = due.year, let month = due.month, let day = due.day {
            // Components rather than `due.date`: the ones Reminders writes carry
            // no calendar, and a floating time means this Mac's wall clock.
            var parts = DateComponents(year: year, month: month, day: day)
            if let hour = due.hour {
                parts.hour = hour
                parts.minute = due.minute ?? 0
                scheduledAt = calendar.date(from: parts)
            } else {
                dueDay = calendar.date(from: parts)
            }
        }

        return CapturedReminder(
            title: title,
            notes: (notes ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
            priority: self.priority(fromEventKit: priority),
            dueDay: dueDay,
            scheduledAt: scheduledAt
        )
    }

    /// Compares only the fields we write. EventKit hands components back with
    /// a calendar and time zone filled in, so plain `==` would call every
    /// reminder changed, save it, fire a store-changed notification, and sync
    /// again — forever.
    static func sameDue(_ a: DateComponents?, _ b: DateComponents?) -> Bool {
        switch (a, b) {
        case (nil, nil): return true
        case let (a?, b?):
            return a.year == b.year && a.month == b.month && a.day == b.day
                && a.hour == b.hour && a.minute == b.minute
        default: return false
        }
    }

    /// The tasks somebody ticked off in Reminders.
    ///
    /// A ticked reminder on an open task means one of two opposite things: it
    /// was ticked over there, or the task was reopened here after we had
    /// published it as done. `publishedOpen` — the tasks we last left unticked —
    /// tells them apart. Only the first is read back; the second is Cadence's
    /// change, and the push that follows unticks the reminder.
    static func completedElsewhere(
        reminders: [(taskID: String, isCompleted: Bool)],
        openTaskIDs: Set<String>,
        publishedOpen: Set<String>
    ) -> [String] {
        var seen = Set<String>()
        return reminders.compactMap { reminder in
            guard reminder.isCompleted,
                  openTaskIDs.contains(reminder.taskID),
                  publishedOpen.contains(reminder.taskID),
                  seen.insert(reminder.taskID).inserted
            else { return nil }
            return reminder.taskID
        }
    }
}
