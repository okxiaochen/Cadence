import Foundation
import GRDB
#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif

/// A repeating task, one at a time.
///
/// There is never more than one of a series still to do. Finishing it makes
/// the next, here in the store, so a tick in the window, on a phone, in
/// Reminders, from the command line or by an AI all do the same.
///
/// The next one's id is worked out from the last one's. Two copies that are
/// out of touch and both finish the same task have then made the same task
/// twice over, which is one task, and not two with the same name.
extension TodoRepository {

    static func successorID(of id: String) -> String { derivedID("next/" + id) }

    private static func derivedID(_ text: String) -> String {
        var bytes = Array(SHA256.hash(data: Data(("cadence/" + text).utf8)).prefix(16))
        bytes[6] = bytes[6] & 0x0F | 0x80
        bytes[8] = bytes[8] & 0x3F | 0x80
        let hex = bytes.map { String(format: "%02X", $0) }.joined()
        var out = "", taken = hex.startIndex
        for length in [8, 4, 4, 4, 12] {
            let end = hex.index(taken, offsetBy: length)
            out += (out.isEmpty ? "" : "-") + hex[taken..<end]
            taken = end
        }
        return out
    }

    /// What finishing these would make, so that undoing it can take it back.
    static func successorIDs(_ db: Database, of ids: [String]) throws -> [String] {
        try ids.flatMap { id -> [String] in
            guard try fetch(db, id: id)?.repeatRule != nil else { return [] }
            let next = successorID(of: id)
            return try [next] + descendants(db, of: id).map { derivedID(next + "/" + $0.id) }
        }
    }

    private static func descendants(_ db: Database, of id: String) throws -> [Todo] {
        try Todo.fetchAll(db, sql: """
            WITH RECURSIVE under(id, depth) AS (
              SELECT id, 1 FROM task WHERE parentID = ?
              UNION SELECT task.id, depth + 1 FROM task JOIN under ON task.parentID = under.id WHERE depth < 20
            )
            SELECT task.* FROM task JOIN under ON under.id = task.id ORDER BY under.depth, task.sortOrder, task.id
            """, arguments: [id])
    }

    /// Sets how often a task repeats, or stops it.
    ///
    /// A date the rule never falls on is moved to the first that it does,
    /// unless `keepingDate`: somebody who says "on the 1st" of a task for the
    /// 5th means the next 1st, but one who gave the day as well means the day.
    static func setRepeat(
        _ db: Database, id: String, rule: RepeatRule?, keepingDate: Bool = false,
        now: Date = Date(), calendar: Calendar = .current
    ) throws {
        guard var todo = try fetch(db, id: id) else { return }
        guard let rule else {
            todo.setRepeat(nil, on: now, calendar: calendar)
            return try update(db, todo)
        }
        let today = calendar.startOfDay(for: now)
        let current = todo.dueAt.map { calendar.startOfDay(for: $0) }
        var day = current ?? today
        if !keepingDate || current == nil, rule.first(onOrAfter: day, calendar: calendar) != day {
            day = rule.first(onOrAfter: max(day, today), calendar: calendar)
        }
        todo.setRepeat(rule, on: day, calendar: calendar)
        try update(db, todo)
        if day != current { try moveToDay(db, id: id, day: day, calendar: calendar) }
    }

    /// Makes the one after `done`, which has just been finished.
    static func continueSeries(_ db: Database, after done: Todo, now: Date, calendar: Calendar) throws {
        guard done.parentID == nil, let rule = done.repeats else { return }
        let id = successorID(of: done.id)
        guard try fetch(db, id: id) == nil else { return }

        // Counted from the day this one was for and not from when it was done,
        // or moved to: February's bill paid on the 5th is followed by March the
        // 1st. Days already gone are passed over.
        let today = calendar.startOfDay(for: now)
        let due = done.dueAt.map { calendar.startOfDay(for: $0) }
        let meant = done.repeatDay.flatMap { RepeatRule.day($0, calendar: calendar) } ?? due ?? today
        let after = calendar.date(byAdding: .day, value: 1, to: max(meant, due ?? meant)) ?? today
        let day = rule.next(from: meant, notBefore: max(after, today), calendar: calendar)
        // That was the last of them.
        guard !rule.hasEnded(by: day, calendar: calendar) else { return }
        let shift = calendar.dateComponents([.day], from: due ?? day, to: day).day ?? 0

        try copy(db, done, id: id, parentID: nil, shift: shift, now: now, calendar: calendar) { next in
            next.dueAt = next.dueAt ?? day
            next.repeatRule = done.repeatRule
            next.repeatDay = RepeatRule.stamp(day, calendar: calendar)
        }
        var made = [done.id: id]
        for child in try descendants(db, of: done.id) {
            guard let parent = child.parentID.flatMap({ made[$0] }) else { continue }
            let childID = derivedID(id + "/" + child.id)
            made[child.id] = childID
            guard try fetch(db, id: childID) == nil else { continue }
            try copy(db, child, id: childID, parentID: parent, shift: shift, now: now, calendar: calendar)
        }
    }

    /// The same task again, still to do, `shift` days later. What was recorded
    /// on it stays with the one it was recorded on.
    private static func copy(
        _ db: Database, _ old: Todo, id: String, parentID: String?, shift: Int, now: Date, calendar: Calendar,
        _ change: (inout Todo) -> Void = { _ in }
    ) throws {
        func later(_ date: Date) -> Date { calendar.date(byAdding: .day, value: shift, to: date) ?? date }
        var next = Todo(
            id: id, title: old.title, notes: old.notes, status: .todo, priority: old.priority,
            estimateMinutes: old.estimateMinutes, projectID: old.projectID, parentID: parentID,
            dueAt: old.dueAt.map(later), deferAt: old.deferAt.map(later),
            sortOrder: old.sortOrder, createdAt: now, updatedAt: now
        )
        change(&next)
        let tags = try String.fetchAll(db, sql: "SELECT tagID FROM task_tag WHERE taskID = ?", arguments: [old.id])
        try insert(db, next, tagIDs: tags)
        guard let block = try TimeBlock.fetchOne(
            db, sql: "SELECT * FROM time_block WHERE taskID = ? ORDER BY startAt", arguments: [old.id]
        ) else { return }
        let start = later(block.startAt)
        try insertBlock(db, TimeBlock(
            id: derivedID(id + "/block"), taskID: id,
            startAt: start, endAt: start.addingTimeInterval(block.endAt.timeIntervalSince(block.startAt)),
            isAllDay: block.isAllDay, source: block.source, createdAt: now
        ))
    }

    /// A finished one has been put back: the one that followed it goes, if
    /// nobody has done anything with it since.
    static func takeBackSeries(_ db: Database, before reopened: Todo) throws {
        guard reopened.repeatRule != nil, let next = try fetch(db, id: successorID(of: reopened.id)) else { return }
        for task in try [next] + descendants(db, of: next.id) {
            guard task.status.isOpen, task.updatedAt == task.createdAt,
                  try ProgressRepository.entries(db, taskID: task.id).isEmpty else { return }
        }
        try delete(db, id: next.id)
    }
}
