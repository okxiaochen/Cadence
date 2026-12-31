import Foundation

/// One line in the menu bar agenda: either a scheduled block, or a task that
/// has a day but no time.
struct AgendaItem: Identifiable, Hashable {
    var todo: Todo
    var project: Project?
    /// Nil for an all-day item.
    var interval: DateInterval?
    var blockID: String?
    /// The day this belongs under.
    var day: Date

    var id: String { blockID ?? todo.id }
    var isAllDay: Bool { interval == nil }

    func hasPassed(_ now: Date) -> Bool {
        guard let interval else { return false }
        return interval.end <= now
    }

    func isUnderway(_ now: Date) -> Bool {
        guard let interval else { return false }
        return interval.contains(now)
    }

    /// Time has run out on this and it is still open — either it belongs to a
    /// day before today, or its block ended earlier today.
    ///
    /// An all-day task due today is deliberately not overdue: it has no moment
    /// to be late against until the day itself is over.
    func isOverdue(_ now: Date, calendar: Calendar = .current) -> Bool {
        guard !todo.isCompleted else { return false }
        if day < calendar.startOfDay(for: now) { return true }
        return hasPassed(now)
    }

    /// Whole days between the day this belongs to and today; 0 for something
    /// that only fell behind earlier today.
    func daysLate(_ now: Date, calendar: Calendar = .current) -> Int {
        let startOfToday = calendar.startOfDay(for: now)
        guard day < startOfToday else { return 0 }
        return calendar.dateComponents([.day], from: day, to: startOfToday).day ?? 0
    }
}

struct AgendaSection: Identifiable, Hashable {
    enum Kind: String {
        case overdue, today, tomorrow, upcoming
    }

    var kind: Kind
    var title: String
    var items: [AgendaItem]
    /// The one day this is, where each has a section to itself.
    var day: Date?

    var id: String { day.map { ISO.string($0) } ?? kind.rawValue }
}

/// Turns scheduled work into the groups the menu bar and `cadence agenda` show.
/// Pure, so the grouping can be tested without a status item or a database.
enum AgendaBuilder {

    /// How far `cadence agenda` looks ahead when it is not told.
    static let upcomingDays = 14

    static func sections(
        blocks: [ScheduledBlock],
        allDay: [TodoDetail],
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> [AgendaSection] {
        sections(
            from: items(blocks: blocks, allDay: allDay, calendar: calendar),
            now: now,
            calendar: calendar
        )
    }

    static func sections(
        from items: [AgendaItem],
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> [AgendaSection] {
        let startOfToday = calendar.startOfDay(for: now)
        guard let startOfTomorrow = calendar.date(byAdding: .day, value: 1, to: startOfToday),
              let startOfDayAfter = calendar.date(byAdding: .day, value: 2, to: startOfToday),
              let horizon = calendar.date(byAdding: .day, value: upcomingDays, to: startOfToday)
        else { return [] }

        // Work that has run out of time leads the list in its own section,
        // rather than being mixed into today's where nothing distinguishes it.
        // The risk of a section is that it gets collapsed and forgotten, so it
        // sits above today rather than below it and keeps its count visible
        // when closed — see `MenuBarView.sectionHeader`.
        let untilTomorrow = items.filter { $0.day < startOfTomorrow }
        let overdue = untilTomorrow.filter { $0.isOverdue(now, calendar: calendar) }
        let today = untilTomorrow.filter { !$0.isOverdue(now, calendar: calendar) }
        let tomorrow = items.filter { $0.day >= startOfTomorrow && $0.day < startOfDayAfter }
        let upcoming = items.filter { $0.day >= startOfDayAfter && $0.day < horizon }

        return [
            AgendaSection(kind: .overdue, title: "Overdue", items: overdue),
            AgendaSection(kind: .today, title: "Today", items: today),
            AgendaSection(kind: .tomorrow, title: "Tomorrow", items: tomorrow),
            AgendaSection(kind: .upcoming, title: "Upcoming", items: upcoming)
        ]
        .filter { !$0.items.isEmpty }
    }

    /// What the menu bar shows: what has run out of time, today, and then the
    /// `count` days after it under a heading each.
    ///
    /// A heading each because a row has no room to say which day it is on. The
    /// days past tomorrow shared one, and a task with no time of day said "All
    /// day" there without saying which.
    static func days(
        _ count: Int,
        from items: [AgendaItem],
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> [AgendaSection] {
        let startOfToday = calendar.startOfDay(for: now)
        let overdue = items.filter { $0.isOverdue(now, calendar: calendar) }
        let ahead = Dictionary(grouping: items.filter { !$0.isOverdue(now, calendar: calendar) }) { $0.day }

        let days = (0...max(0, count)).compactMap { offset -> AgendaSection? in
            guard let day = calendar.date(byAdding: .day, value: offset, to: startOfToday),
                  let items = ahead[day]
            else { return nil }
            return AgendaSection(
                kind: offset == 0 ? .today : offset == 1 ? .tomorrow : .upcoming,
                title: DayBucket.day(day).title(now: now, calendar: calendar),
                items: items,
                day: day
            )
        }
        return (overdue.isEmpty ? [] : [AgendaSection(kind: .overdue, title: "Overdue", items: overdue)]) + days
    }

    static func items(
        blocks: [ScheduledBlock],
        allDay: [TodoDetail],
        calendar: Calendar = .current
    ) -> [AgendaItem] {
        let timed = blocks
            .filter { !$0.todo.status.isTerminal }
            .map { block in
                AgendaItem(
                    todo: block.todo,
                    project: block.project,
                    interval: block.interval,
                    blockID: block.block.id,
                    day: calendar.startOfDay(for: block.block.startAt)
                )
            }

        let untimed = allDay
            .filter { !$0.todo.status.isTerminal }
            .compactMap { detail -> AgendaItem? in
                guard let due = detail.todo.dueAt else { return nil }
                return AgendaItem(
                    todo: detail.todo,
                    project: detail.project,
                    interval: nil,
                    blockID: nil,
                    day: calendar.startOfDay(for: due)
                )
            }

        // All-day items lead the day, then everything in time order.
        //
        // Two all-day items on the same day have nothing to order them by but
        // the order the user put them in, which is `sortOrder` — the same one
        // the lists sort by, and the one `nextSortOrder` pushes a new task to
        // the end of. Ordering them by title instead read as arbitrary from
        // the outside: a task added from the menu bar landed wherever its
        // first character fell, rather than under the one added before it.
        return (timed + untimed).sorted { lhs, rhs in
            if lhs.day != rhs.day { return lhs.day < rhs.day }
            switch (lhs.interval, rhs.interval) {
            case (nil, nil):
                guard lhs.todo.sortOrder == rhs.todo.sortOrder else {
                    return lhs.todo.sortOrder < rhs.todo.sortOrder
                }
                return lhs.todo.id < rhs.todo.id
            case (nil, _): return true
            case (_, nil): return false
            case let (left?, right?):
                guard left.start == right.start else { return left.start < right.start }
                return lhs.todo.id < rhs.todo.id
            }
        }
    }

    /// What the menu bar header says about today.
    ///
    /// An enum rather than an optional item: "no next thing" and "nothing
    /// today" are different situations, and reporting the first as the second
    /// told people their day was empty while the list underneath showed three
    /// tasks on it.
    enum Focus: Equatable {
        case underway(AgendaItem)
        case next(AgendaItem)
        /// Time has passed for this many open items today.
        case overdue(count: Int)
        case allDone(count: Int)
        case empty
    }

    static func focus(
        in items: [AgendaItem],
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> Focus {
        let today = items.filter { calendar.isDate($0.day, inSameDayAs: now) }

        if let underway = today.first(where: { $0.isUnderway(now) && !$0.todo.isCompleted }) {
            return .underway(underway)
        }
        if let next = today.first(where: { item in
            guard let interval = item.interval, !item.todo.isCompleted else { return false }
            return interval.start > now
        }) {
            return .next(next)
        }

        guard !today.isEmpty else { return .empty }

        let open = today.filter { !$0.todo.isCompleted }
        return open.isEmpty ? .allDone(count: today.count) : .overdue(count: open.count)
    }
}
