import Foundation

/// The week behind and the week ahead, in one list to go down once.
///
/// What was finished; what had a day and missed it; what has no day and has
/// gone quiet; and then the days to come, to see which of them is too full.
/// The two in the middle are the ones that want something decided.
///
/// The week is the last seven days and not the one on the calendar. Somebody
/// does this on a Friday, and somebody else on Monday morning, when a calendar
/// week would have nothing in it yet.
enum WeekReview {
    static let days = 7

    enum SectionID {
        static let done = "review-done"
        static let pastDue = "review-past-due"
        static let stalled = "review-stalled"
    }

    /// The first moment that counts: six days before today began.
    static func start(now: Date, calendar: Calendar) -> Date {
        let today = calendar.startOfDay(for: now)
        return calendar.date(byAdding: .day, value: 1 - days, to: today) ?? today
    }

    /// As far ahead as Upcoming gives every day a heading of its own.
    static func end(now: Date, calendar: Calendar) -> Date {
        let today = calendar.startOfDay(for: now)
        return calendar.date(byAdding: .day, value: TodoQuery.glanceDays + 1, to: today) ?? now
    }

    static func quietBefore(now: Date, calendar: Calendar) -> Date {
        calendar.date(byAdding: .day, value: -StalledList.quietDays, to: now) ?? now
    }

    /// When the sidebar says how much there is to decide: Friday to Sunday.
    /// On a Tuesday the same number is only something to feel bad about.
    static func isTime(now: Date, calendar: Calendar) -> Bool {
        [6, 7, 1].contains(calendar.component(.weekday, from: now))
    }

    /// The last time anything happened to it.
    static func quietSince(_ detail: TodoDetail) -> Date {
        max(detail.todo.updatedAt, detail.progress.lastAt ?? .distantPast)
    }

    private enum Place: Hashable {
        case done, pastDue, stalled, day(Date)
    }

    private static func place(_ detail: TodoDetail, now: Date, calendar: Calendar) -> Place? {
        let todo = detail.todo
        if todo.status == .done {
            guard let finished = todo.completedAt else { return nil }
            return finished >= start(now: now, calendar: calendar) ? .done : nil
        }
        guard !todo.status.isTerminal else { return nil }
        let asleep = todo.deferAt.map { $0 > now } ?? false
        guard let due = todo.dueAt else {
            // A step has no day because what it is a step of has one, or has
            // not; it is that which is stalled.
            let quiet = quietSince(detail) < quietBefore(now: now, calendar: calendar)
            return todo.parentID == nil && !asleep && quiet ? .stalled : nil
        }
        if due < calendar.startOfDay(for: now) { return asleep ? nil : .pastDue }
        return due < end(now: now, calendar: calendar) ? .day(calendar.startOfDay(for: due)) : nil
    }

    static func sections(rows: [TodoDetail], now: Date, calendar: Calendar) -> [TodoSection] {
        var placed: [Place: [TodoDetail]] = [:]
        for var root in rows {
            let own = place(root, now: now, calendar: calendar)
            var beneath: [TodoDetail] = []
            for var child in root.children {
                let its = place(child, now: now, calendar: calendar)
                if let its, its != own {
                    // Finished this week under something that is not, or due on
                    // a day of its own: it is said where it belongs.
                    child.parentTitle = root.todo.title
                    child.project = child.project ?? root.project
                    placed[its, default: []].append(child)
                } else {
                    beneath.append(child)
                }
            }
            if let own {
                root.children = beneath
                placed[own, default: []].append(root)
            }
        }

        // There with nothing in it too: "nothing" is the answer to a question
        // that was asked.
        var sections = [TodoSection(
            id: SectionID.done, title: "Done in the Last \(days) Days", symbolName: nil, colorHex: nil,
            items: byProject(placed[.done] ?? [])
        )]
        if let late = placed[.pastDue] {
            sections.append(TodoSection(
                id: SectionID.pastDue, title: "Past Due", symbolName: "exclamationmark.triangle", colorHex: nil,
                items: late.sorted {
                    let (lhs, rhs) = ($0.todo.dueAt ?? now, $1.todo.dueAt ?? now)
                    return lhs != rhs ? lhs < rhs : $0.id < $1.id
                }
            ))
        }
        if let quiet = placed[.stalled] {
            sections.append(TodoSection(
                id: SectionID.stalled, title: "Stalled", symbolName: nil, colorHex: nil,
                items: quiet.sorted {
                    let (lhs, rhs) = (quietSince($0), quietSince($1))
                    return lhs != rhs ? lhs < rhs : $0.id < $1.id
                }
            ))
        }

        let today = calendar.startOfDay(for: now)
        for offset in 0...TodoQuery.glanceDays {
            guard let day = calendar.date(byAdding: .day, value: offset, to: today) else { continue }
            let bucket = DayBucket.day(day)
            sections.append(TodoSection(
                id: bucket.id, title: bucket.title(now: now, calendar: calendar), symbolName: nil, colorHex: nil,
                items: TodoGrouper.sort(placed[.day(day)] ?? [], by: .manual),
                sortKey: bucket.sortKey, date: day, acceptsQuickAdd: true
            ))
        }
        return sections
    }

    /// By project, those filed nowhere last, and the latest first in each.
    private static func byProject(_ rows: [TodoDetail]) -> [TodoDetail] {
        rows.sorted {
            if $0.project?.id != $1.project?.id {
                guard let lhs = $0.project else { return false }
                guard let rhs = $1.project else { return true }
                let order = lhs.name.localizedStandardCompare(rhs.name)
                return order == .orderedSame ? lhs.id < rhs.id : order == .orderedAscending
            }
            let (lhs, rhs) = ($0.todo.completedAt ?? .distantPast, $1.todo.completedAt ?? .distantPast)
            return lhs != rhs ? lhs > rhs : $0.id < $1.id
        }
    }
}
