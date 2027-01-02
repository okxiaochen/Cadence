import Foundation
import GRDB

/// All reads and writes for tasks. Pure functions over a `Database` so they can
/// be composed inside a single transaction (which is what makes one AI turn or
/// one drag a single undo step).
enum TodoRepository {

    // MARK: - Reading

    /// Resolves a `TodoQuery` into fully-populated rows: matched tasks, their
    /// parents (so a matched subtask is shown in context), children, tags and
    /// blocks — in a fixed number of queries regardless of result size.
    static func fetchDetails(
        _ db: Database,
        query: TodoQuery,
        now: Date = Date(),
        calendar: Calendar = .current
    ) throws -> [TodoDetail] {
        let predicate = Self.predicate(for: query, now: now, calendar: calendar)
        let matched = try Todo.fetchAll(
            db,
            sql: "SELECT * FROM task WHERE \(predicate.sql)",
            arguments: predicate.arguments
        )
        guard !matched.isEmpty else { return [] }

        var byID = Dictionary(uniqueKeysWithValues: matched.map { ($0.id, $0) })

        // Pull in parents of matched subtasks so they render nested.
        let missingParents = Set(matched.compactMap(\.parentID)).subtracting(byID.keys)
        if !missingParents.isEmpty {
            for parent in try fetch(db, ids: missingParents) { byID[parent.id] = parent }
        }

        // Pull in the children of every root we are about to show.
        let rootIDs = byID.values.filter { $0.parentID == nil }.map(\.id)
        if !rootIDs.isEmpty {
            var sql = "SELECT * FROM task WHERE parentID IN (\(placeholders(rootIDs.count)))"
            if !query.showsCompleted && !query.selection.isLogbook {
                sql += " AND status NOT IN ('done', 'cancelled')"
            }
            for child in try Todo.fetchAll(db, sql: sql, arguments: StatementArguments(rootIDs)) {
                byID[child.id] = child
            }
        }

        let ids = Array(byID.keys)
        let tagsByTask = try tagMap(db, taskIDs: ids)
        let blocksByTask = try blockMap(db, taskIDs: ids)
        let progressByTask = try ProgressRepository.summaries(db, taskIDs: ids)
        let projects = try Project.fetchAll(db)
        let projectsByID = Dictionary(uniqueKeysWithValues: projects.map { ($0.id, $0) })

        func detail(_ todo: Todo) -> TodoDetail {
            TodoDetail(
                todo: todo,
                project: todo.projectID.flatMap { projectsByID[$0] },
                tags: tagsByTask[todo.id] ?? [],
                blocks: blocksByTask[todo.id] ?? [],
                progress: progressByTask[todo.id] ?? ProgressSummary()
            )
        }

        let childrenByParent = Dictionary(grouping: byID.values.filter { $0.parentID != nil }) {
            $0.parentID!
        }

        return byID.values
            .filter { $0.parentID == nil }
            .sorted { $0.sortOrder < $1.sortOrder }
            .map { root in
                var row = detail(root)
                row.children = (childrenByParent[root.id] ?? [])
                    .sorted { $0.sortOrder < $1.sortOrder }
                    .map(detail)
                return row
            }
    }

    static func fetch(_ db: Database, id: String) throws -> Todo? {
        try Todo.fetchOne(db, sql: "SELECT * FROM task WHERE id = ?", arguments: [id])
    }

    static func fetch(_ db: Database, externalID: String) throws -> Todo? {
        try Todo.fetchOne(
            db, sql: "SELECT * FROM task WHERE externalID = ?", arguments: [externalID]
        )
    }

    /// Which of these external ids Cadence already has a task for.
    ///
    /// Asked before an import so the model proposes only what is missing. It
    /// returns the ids rather than the tasks because that is all the caller
    /// needs, and because a work item the user has since deleted the task for
    /// should read as absent, not as an error.
    static func externalIDs(
        _ db: Database, in candidates: some Collection<String>
    ) throws -> Set<String> {
        guard !candidates.isEmpty else { return [] }
        let found = try String.fetchAll(
            db,
            sql: """
                SELECT externalID FROM task
                WHERE externalID IN (\(placeholders(candidates.count)))
                """,
            arguments: StatementArguments(Array(candidates))
        )
        return Set(found)
    }

    static func fetch(_ db: Database, ids: some Collection<String>) throws -> [Todo] {
        guard !ids.isEmpty else { return [] }
        return try Todo.fetchAll(
            db,
            sql: "SELECT * FROM task WHERE id IN (\(placeholders(ids.count)))",
            arguments: StatementArguments(Array(ids))
        )
    }

    /// One fully-populated row, used by the inspector.
    static func fetchDetail(_ db: Database, id: String) throws -> TodoDetail? {
        guard let todo = try fetch(db, id: id) else { return nil }
        let children = try Todo.fetchAll(
            db,
            sql: "SELECT * FROM task WHERE parentID = ? ORDER BY sortOrder",
            arguments: [id]
        )
        let ids = [id] + children.map(\.id)
        let tagsByTask = try tagMap(db, taskIDs: ids)
        let blocksByTask = try blockMap(db, taskIDs: ids)
        let progressByTask = try ProgressRepository.summaries(db, taskIDs: ids)
        let project = try todo.projectID.flatMap {
            try Project.fetchOne(db, sql: "SELECT * FROM project WHERE id = ?", arguments: [$0])
        }
        return TodoDetail(
            todo: todo,
            project: project,
            tags: tagsByTask[id] ?? [],
            blocks: blocksByTask[id] ?? [],
            children: children.map {
                TodoDetail(
                    todo: $0,
                    project: project,
                    tags: tagsByTask[$0.id] ?? [],
                    blocks: blocksByTask[$0.id] ?? [],
                    progress: progressByTask[$0.id] ?? ProgressSummary()
                )
            },
            progress: progressByTask[id] ?? ProgressSummary(),
            progressEntries: try ProgressRepository.entries(db, taskID: id)
        )
    }

    /// `showsOverdue` is passed in rather than read from `Preferences`: this
    /// runs on the database queue and `Preferences` is main-actor. A badge
    /// counting what its own list will not show is the bug worth the argument.
    static func counts(
        _ db: Database,
        now: Date = Date(),
        calendar: Calendar = .current,
        showsOverdue: Bool = true
    ) throws -> [SmartList: Int] {
        var result: [SmartList: Int] = [:]
        for list in SmartList.allCases where list != .logbook {
            if list == .review {
                result[list] = try undecided(db, now: now, calendar: calendar)
                continue
            }
            let query = TodoQuery(selection: .smart(list), showsOverdue: showsOverdue)
            result[list] = try count(db, query: query, now: now, calendar: calendar)
        }
        return result
    }

    /// How much of the weekly review wants something decided, on the days it is
    /// the time for one. A late step of something late is the one decision.
    private static func undecided(_ db: Database, now: Date, calendar: Calendar) throws -> Int {
        guard WeekReview.isTime(now: now, calendar: calendar) else { return 0 }
        return try Int.fetchOne(db, sql: """
            SELECT COUNT(*) FROM task
            WHERE (\(pastDue) AND NOT EXISTS (
                SELECT 1 FROM task p WHERE p.id = task.parentID AND p.status IN ('inbox', 'todo', 'doing')
                  AND (p.deferAt IS NULL OR p.deferAt <= :now) AND p.dueAt < :startOfToday
              ))
              OR (\(quiet) AND parentID IS NULL)
            """, arguments: [
                "now": now, "startOfToday": calendar.startOfDay(for: now),
                "quietBefore": WeekReview.quietBefore(now: now, calendar: calendar),
            ]) ?? 0
    }

    static func count(_ db: Database, query: TodoQuery, now: Date, calendar: Calendar) throws -> Int {
        let predicate = Self.predicate(for: query, now: now, calendar: calendar)
        return try Int.fetchOne(
            db,
            sql: "SELECT COUNT(*) FROM task WHERE \(predicate.sql)",
            arguments: predicate.arguments
        ) ?? 0
    }

    // MARK: - Writing

    @discardableResult
    static func insert(_ db: Database, _ todo: Todo, tagIDs: [String] = []) throws -> Todo {
        var todo = todo
        if todo.parentID != nil { todo.repeatRule = nil; todo.repeatDay = nil }
        if todo.sortOrder == 0 {
            todo.sortOrder = try nextSortOrder(db, parentID: todo.parentID)
        }
        try todo.insert(db)
        try setTags(db, taskID: todo.id, tagIDs: tagIDs)
        return todo
    }

    static func update(_ db: Database, _ todo: Todo) throws {
        var todo = todo
        todo.updatedAt = Date()
        if todo.parentID != nil { todo.repeatRule = nil; todo.repeatDay = nil }
        try todo.update(db)
    }

    static func delete(_ db: Database, id: String) throws {
        try db.execute(sql: "DELETE FROM task WHERE id = ?", arguments: [id])
    }

    static func setStatus(
        _ db: Database, id: String, status: TodoStatus, now: Date = Date(), calendar: Calendar = .current
    ) throws {
        guard var todo = try fetch(db, id: id) else { return }
        let wasOpen = todo.status.isOpen
        todo.status = status
        todo.completedAt = status.isTerminal ? now : nil
        try update(db, todo)
        // Finishing something stops its clock. Here rather than at the call
        // sites so every path maintains it — checking a row off, the context
        // menu, ⌘⏎, an AI turn — and so a completed task can never go on
        // quietly accruing time in the menu bar.
        if status.isTerminal {
            try ProgressRepository.stopSession(db, taskID: id, at: now)
        }
        // Cancelled as well as done: not doing it this week is not giving it
        // up. That is said by stopping the repeat, or deleting the task.
        if wasOpen, status.isTerminal {
            try continueSeries(db, after: todo, now: now, calendar: calendar)
        } else if !wasOpen, status.isOpen {
            try takeBackSeries(db, before: todo)
        }
    }

    /// Completes a task and whatever is left open underneath it.
    static func complete(_ db: Database, id: String, now: Date = Date(), calendar: Calendar = .current) throws {
        try setStatus(db, id: id, status: .done, now: now, calendar: calendar)
        let children = try Todo.fetchAll(
            db,
            sql: "SELECT * FROM task WHERE parentID = ? AND status NOT IN ('done', 'cancelled')",
            arguments: [id]
        )
        for child in children {
            try setStatus(db, id: child.id, status: .done, now: now)
        }
    }

    static func setTags(_ db: Database, taskID: String, tagIDs: [String]) throws {
        try db.execute(sql: "DELETE FROM task_tag WHERE taskID = ?", arguments: [taskID])
        for tagID in Set(tagIDs) {
            try TaskTag(taskID: taskID, tagID: tagID).insert(db)
        }
    }

    /// Moves a task to another day, keeping its time of day if it had one:
    /// dragging a 10am task from Wednesday to Friday should still be 10am.
    static func moveToDay(
        _ db: Database,
        id: String,
        day: Date,
        calendar: Calendar = .current
    ) throws {
        guard let todo = try fetch(db, id: id) else { return }
        let block = try TimeBlock.fetchAll(
            db,
            sql: "SELECT * FROM time_block WHERE taskID = ? ORDER BY startAt",
            arguments: [id]
        ).first

        if var block {
            let time = calendar.dateComponents([.hour, .minute], from: block.startAt)
            guard let start = calendar.date(
                bySettingHour: time.hour ?? 9,
                minute: time.minute ?? 0,
                second: 0,
                of: day
            ) else { return }
            let duration = block.endAt.timeIntervalSince(block.startAt)
            block.startAt = start
            block.endAt = start.addingTimeInterval(duration)
            try updateBlock(db, block)
        } else {
            var updated = todo
            updated.dueAt = calendar.startOfDay(for: day)
            try update(db, updated)
        }
    }

    /// Places `ids` immediately before or after `targetID` in manual order,
    /// keeping the order they were given in.
    ///
    /// Sort orders are fractional so an insert is one UPDATE per moved row
    /// rather than a renumber of the whole list — but repeated inserts into the
    /// same gap do eventually exhaust it, so a gap too small to divide triggers
    /// a renumber of the siblings first.
    static func reorder(
        _ db: Database,
        ids: [String],
        relativeTo targetID: String,
        placeAfter: Bool
    ) throws {
        let moving = try fetch(db, ids: ids)
        guard !moving.isEmpty, var target = try fetch(db, id: targetID) else { return }
        let ordered = ids.compactMap { id in moving.first { $0.id == id } }

        func neighbourOrder() throws -> Double? {
            let comparison = placeAfter ? ">" : "<"
            let extreme = placeAfter ? "MIN" : "MAX"
            let excluded = ids + [targetID]
            var arguments: [any DatabaseValueConvertible] = [target.sortOrder]
            if let parentID = target.parentID { arguments.append(parentID) }
            arguments.append(contentsOf: excluded)
            return try Double.fetchOne(db, sql: """
                SELECT \(extreme)(sortOrder) FROM task
                WHERE sortOrder \(comparison) ?
                  AND parentID IS \(target.parentID == nil ? "NULL" : "?")
                  AND id NOT IN (\(placeholders(excluded.count)))
                """, arguments: StatementArguments(arguments))
        }

        var lower = placeAfter ? target.sortOrder : (try neighbourOrder() ?? target.sortOrder - 2000)
        var upper = placeAfter ? (try neighbourOrder() ?? target.sortOrder + 2000) : target.sortOrder

        // The gap can no longer be divided into distinct doubles: spread the
        // siblings back out on a whole-number scale and take the new bounds.
        if (upper - lower) / Double(ordered.count + 1) < 0.000_001 {
            try renumberSiblings(db, parentID: target.parentID)
            guard let refreshed = try fetch(db, id: targetID) else { return }
            target = refreshed
            lower = placeAfter ? target.sortOrder : (try neighbourOrder() ?? target.sortOrder - 1000)
            upper = placeAfter ? (try neighbourOrder() ?? target.sortOrder + 1000) : target.sortOrder
        }

        let step = (upper - lower) / Double(ordered.count + 1)
        for (index, todo) in ordered.enumerated() {
            var updated = todo
            // A task dropped among a parent's children becomes one of them.
            updated.parentID = target.parentID
            updated.sortOrder = lower + step * Double(index + 1)
            try update(db, updated)
        }
    }

    private static func renumberSiblings(_ db: Database, parentID: String?) throws {
        let sql = parentID == nil
            ? "SELECT * FROM task WHERE parentID IS NULL ORDER BY sortOrder"
            : "SELECT * FROM task WHERE parentID = ? ORDER BY sortOrder"
        let arguments: StatementArguments = parentID == nil ? [] : [parentID]
        for (index, todo) in try Todo.fetchAll(db, sql: sql, arguments: arguments).enumerated() {
            var updated = todo
            updated.sortOrder = Double((index + 1) * 1000)
            try update(db, updated)
        }
    }

    static func nextSortOrder(_ db: Database, parentID: String?) throws -> Double {
        let sql = parentID == nil
            ? "SELECT MAX(sortOrder) FROM task WHERE parentID IS NULL"
            : "SELECT MAX(sortOrder) FROM task WHERE parentID = ?"
        let arguments: StatementArguments = parentID == nil ? [] : [parentID]
        let max = try Double.fetchOne(db, sql: sql, arguments: arguments) ?? 0
        return max + 1000
    }

    // MARK: - Blocks

    /// Scheduling a task replaces whatever it was scheduled for before: one
    /// task, one date, one block. `dueAt` is kept identical to the block start
    /// so the two are a single concept everywhere above this layer.
    static func insertBlock(_ db: Database, _ block: TimeBlock) throws {
        try db.execute(
            sql: "DELETE FROM time_block WHERE taskID = ? AND id <> ?",
            arguments: [block.taskID, block.id]
        )
        try block.insert(db)
        try alignDate(db, taskID: block.taskID, to: block.startAt)
        try alignEstimate(db, taskID: block.taskID, to: block.durationMinutes)
    }

    static func updateBlock(_ db: Database, _ block: TimeBlock) throws {
        try block.update(db)
        try alignDate(db, taskID: block.taskID, to: block.startAt)
        try alignEstimate(db, taskID: block.taskID, to: block.durationMinutes)
    }

    /// Unscheduling keeps the day but drops the time, so the task becomes an
    /// all-day item rather than losing its date entirely.
    static func deleteBlock(_ db: Database, id: String) throws {
        let block = try fetchBlock(db, id: id)
        try db.execute(sql: "DELETE FROM time_block WHERE id = ?", arguments: [id])
        if let block {
            try alignDate(
                db,
                taskID: block.taskID,
                to: Calendar.current.startOfDay(for: block.startAt)
            )
        }
    }

    private static func alignDate(_ db: Database, taskID: String, to date: Date) throws {
        guard var todo = try fetch(db, id: taskID), todo.dueAt != date else { return }
        todo.dueAt = date
        try update(db, todo)
    }

    /// A scheduled task's estimate *is* the length of its block. Keeping them
    /// as two numbers that disagree helps nobody: dragging a block longer means
    /// the work takes longer.
    private static func alignEstimate(_ db: Database, taskID: String, to minutes: Int) throws {
        guard var todo = try fetch(db, id: taskID), todo.estimateMinutes != minutes else { return }
        todo.estimateMinutes = minutes
        try update(db, todo)
    }

    /// The other direction: setting an estimate resizes the block, keeping its
    /// start. Returns whether a block was resized.
    @discardableResult
    static func setEstimate(_ db: Database, taskID: String, minutes: Int?) throws -> Bool {
        guard var todo = try fetch(db, id: taskID) else { return false }
        todo.estimateMinutes = minutes
        try update(db, todo)

        guard let minutes, var block = try TimeBlock.fetchAll(
            db,
            sql: "SELECT * FROM time_block WHERE taskID = ? ORDER BY startAt",
            arguments: [taskID]
        ).first else { return false }

        let endOfDay = Calendar.current.startOfDay(for: block.startAt).addingTimeInterval(86_400)
        block.endAt = min(
            block.startAt.addingTimeInterval(TimeInterval(max(5, minutes) * 60)),
            endOfDay
        )
        try block.update(db)
        return true
    }

    static func fetchBlock(_ db: Database, id: String) throws -> TimeBlock? {
        try TimeBlock.fetchOne(db, sql: "SELECT * FROM time_block WHERE id = ?", arguments: [id])
    }

    /// Blocks that touch `range`, joined with their task and project so the
    /// grid can render titles and colors without a second pass.
    /// `openOnly` keeps the row count proportional to outstanding work rather
    /// than to history. The agenda reaches back without a lower bound — work
    /// does not stop being overdue after a fortnight — so it is the one caller
    /// whose range can cover years of blocks.
    static func scheduledBlocks(
        _ db: Database,
        in range: DateInterval,
        openOnly: Bool = false
    ) throws -> [ScheduledBlock] {
        let openFilter = openOnly ? """
            AND EXISTS (
              SELECT 1 FROM task
              WHERE task.id = time_block.taskID
                AND task.status IN ('inbox', 'todo', 'doing')
            )
            """ : ""
        let blocks = try TimeBlock.fetchAll(db, sql: """
            SELECT * FROM time_block
            WHERE startAt < :end AND endAt > :start
            \(openFilter)
            ORDER BY startAt
            """, arguments: ["start": range.start, "end": range.end])
        guard !blocks.isEmpty else { return [] }

        let todos = try fetch(db, ids: Set(blocks.map(\.taskID)))
        let todosByID = Dictionary(uniqueKeysWithValues: todos.map { ($0.id, $0) })
        let projects = try Project.fetchAll(db)
        let projectsByID = Dictionary(uniqueKeysWithValues: projects.map { ($0.id, $0) })

        return blocks.compactMap { block in
            guard let todo = todosByID[block.taskID] else { return nil }
            return ScheduledBlock(
                block: block,
                todo: todo,
                project: todo.projectID.flatMap { projectsByID[$0] }
            )
        }
    }

    /// Open tasks that have a date inside `range` but no time block. Those are
    /// the all-day items; anything with a block belongs in the grid instead,
    /// and must not appear in both places.
    static func allDay(_ db: Database, in range: DateInterval, includingDone: Bool = false) throws -> [TodoDetail] {
        let todos = try Todo.fetchAll(db, sql: """
            SELECT * FROM task
            WHERE dueAt IS NOT NULL AND dueAt >= :start AND dueAt < :end
              AND status IN ('inbox', 'todo', 'doing'\(includingDone ? ", 'done'" : ""))
              AND NOT EXISTS (SELECT 1 FROM time_block b WHERE b.taskID = task.id)
            ORDER BY status = 'done', dueAt, priority DESC, sortOrder
            """, arguments: ["start": range.start, "end": range.end])
        guard !todos.isEmpty else { return [] }

        let projects = try Project.fetchAll(db)
        let projectsByID = Dictionary(uniqueKeysWithValues: projects.map { ($0.id, $0) })
        let tagsByTask = try tagMap(db, taskIDs: todos.map(\.id))

        return todos.map { todo in
            TodoDetail(
                todo: todo,
                project: todo.projectID.flatMap { projectsByID[$0] },
                tags: tagsByTask[todo.id] ?? []
            )
        }
    }

    /// Open tasks with unscheduled estimate remaining — the backlog strip the
    /// calendar drags from.
    static func unscheduled(_ db: Database, limit: Int = 100) throws -> [TodoDetail] {
        let todos = try Todo.fetchAll(db, sql: """
            SELECT * FROM task
            WHERE status IN ('inbox', 'todo', 'doing')
              AND NOT EXISTS (SELECT 1 FROM time_block b WHERE b.taskID = task.id)
            ORDER BY
              CASE WHEN dueAt IS NULL THEN 1 ELSE 0 END, dueAt,
              priority DESC, sortOrder
            LIMIT ?
            """, arguments: [limit])
        guard !todos.isEmpty else { return [] }

        let ids = todos.map(\.id)
        let tagsByTask = try tagMap(db, taskIDs: ids)
        let projects = try Project.fetchAll(db)
        let projectsByID = Dictionary(uniqueKeysWithValues: projects.map { ($0.id, $0) })

        return todos.map { todo in
            TodoDetail(
                todo: todo,
                project: todo.projectID.flatMap { projectsByID[$0] },
                tags: tagsByTask[todo.id] ?? []
            )
        }
    }

    // MARK: - Predicate

    struct Predicate {
        var sql: String
        var arguments: StatementArguments
    }

    // 'inbox' is where a reminder typed on a phone comes in. There is no
    // Inbox to read it in, so it is open work like any other.
    private static let open = "status IN ('inbox', 'todo', 'doing')"
    private static let available = "\(open) AND (deferAt IS NULL OR deferAt <= :now)"
    private static let pastDue = "\(available) AND dueAt < :startOfToday"

    /// Nothing has happened on it for a fortnight, and nothing is scheduled
    /// to. Dated work is left out: it has a day and will surface on its own.
    /// Something happening is a progress entry or an edit, whichever is later.
    private static let quiet = """
        \(available) AND dueAt IS NULL AND MAX(
          COALESCE((SELECT MAX(sp.startedAt) FROM progress_entry sp WHERE sp.taskID = task.id), ''),
          task.updatedAt
        ) < :quietBefore
        """

    /// Translates a sidebar selection + search + completed toggle into SQL.
    /// Kept `internal` (not private) so tests can assert on it directly.
    static func predicate(for query: TodoQuery, now: Date, calendar: Calendar) -> Predicate {
        let startOfToday = calendar.startOfDay(for: now)
        let endOfToday = calendar.date(byAdding: .day, value: 1, to: startOfToday) ?? now
        let logbookCutoff = calendar.date(byAdding: .day, value: -TodoQuery.logbookHorizonDays, to: startOfToday) ?? now

        var clauses: [String] = []
        var args: [String: (any DatabaseValueConvertible)?] = [:]

        switch query.selection {
        case .smart(.today), .smart(.upcoming):
            // One list and how far it goes: whatever is in Today is in Upcoming,
            // which is every day there is unless it was asked for fewer.
            let isToday = query.selection == .smart(.today)
            let end = isToday ? endOfToday : query.days.map {
                // The days after today, so the last of them is in.
                calendar.date(byAdding: .day, value: $0 + 1, to: startOfToday) ?? now
            } ?? .distantFuture
            // Put off or not, Upcoming has it: what has a date is there and
            // what has none is in Anytime, so nothing open is in neither.
            let held = isToday ? available : open
            // Only the dated branch narrows. A task carried over from last
            // week but dragged onto today's calendar, or one with a clock
            // running on it, is today's work whatever its date says — so the
            // other two branches hold it either way.
            let dated = query.showsOverdue
                ? "dueAt IS NOT NULL AND dueAt < :end"
                : "dueAt IS NOT NULL AND dueAt >= :startOfToday AND dueAt < :end"
            clauses.append("""
                \(held) AND (
                  (\(dated))
                  OR status = 'doing'
                  OR EXISTS (
                    SELECT 1 FROM time_block b
                    WHERE b.taskID = task.id AND b.startAt >= :startOfToday AND b.startAt < :end
                  )
                )
                """)
            if isToday { args["now"] = now }
            args["startOfToday"] = startOfToday
            args["end"] = end

        case .smart(.anytime):
            // No day on it: the other half of Upcoming. It held everything
            // open once, which made it Upcoming again with the dates in no
            // order. A step of something that has a day goes with that.
            clauses.append("""
                \(open) AND dueAt IS NULL AND NOT EXISTS (
                  SELECT 1 FROM task p
                  WHERE p.id = task.parentID AND p.dueAt IS NOT NULL
                    AND p.status IN ('inbox', 'todo', 'doing')
                )
                """)

        case .smart(.stalled):
            clauses.append(quiet)
            args["now"] = now
            args["quietBefore"] = WeekReview.quietBefore(now: now, calendar: calendar)

        case .smart(.review):
            // What each of these is headed is `WeekReview`'s to say. This is
            // only everything that could be under one of its headings.
            clauses.append("""
                (status = 'done' AND completedAt >= :since)
                OR (\(pastDue))
                OR (\(open) AND dueAt >= :startOfToday AND dueAt < :end)
                OR (\(quiet) AND parentID IS NULL)
                """)
            args["now"] = now
            args["since"] = WeekReview.start(now: now, calendar: calendar)
            args["startOfToday"] = startOfToday
            args["end"] = WeekReview.end(now: now, calendar: calendar)
            args["quietBefore"] = WeekReview.quietBefore(now: now, calendar: calendar)

        case .smart(.logbook):
            clauses.append("status IN ('done', 'cancelled') AND completedAt >= :logbookCutoff")
            args["logbookCutoff"] = logbookCutoff

        case .project(let id):
            clauses.append("projectID = :projectID")
            args["projectID"] = id

        case .tag(let id):
            clauses.append("EXISTS (SELECT 1 FROM task_tag tt WHERE tt.taskID = task.id AND tt.tagID = :tagID)")
            args["tagID"] = id
        }

        // The Logbook is defined by completion and the review in part, so the toggle does not apply.
        if !query.showsCompleted && !query.selection.isLogbook && query.selection != .smart(.review) {
            clauses.append("status NOT IN ('done', 'cancelled')")
        }

        for (index, word) in searchWords(query.searchText).enumerated() {
            clauses.append(searchClause("word\(index)"))
            args["word\(index)"] = likePattern(word)
        }

        return Predicate(
            sql: clauses.map { "(\($0))" }.joined(separator: " AND "),
            arguments: StatementArguments(args)
        )
    }

    // MARK: - Search

    /// A task that was looked for, and enough about it to tell it from the
    /// others that came back.
    struct SearchHit: Hashable {
        var todo: Todo
        var project: Project?
        var parentTitle: String?
        /// The line that has the word, when the title does not.
        var excerpt: String?
    }

    /// Everything that has every one of these words, finished or not.
    ///
    /// What is still open comes first, then what has the words in its title,
    /// then what was touched last. `LIKE` rather than a full-text index: that
    /// splits on spaces, and finds nothing in the middle of a sentence written
    /// in a language that has none.
    static func search(_ db: Database, _ text: String, limit: Int) throws -> [SearchHit] {
        let words = searchWords(text)
        guard !words.isEmpty else { return [] }
        var args: [String: (any DatabaseValueConvertible)?] = ["limit": limit]
        for (index, word) in words.enumerated() { args["word\(index)"] = likePattern(word) }
        let names = words.indices.map { "word\($0)" }
        let todos = try Todo.fetchAll(db, sql: """
            SELECT * FROM task
            WHERE \(names.map(searchClause).joined(separator: " AND "))
            ORDER BY status IN ('done', 'cancelled'),
              NOT (\(names.map { "title LIKE :\($0) ESCAPE '\\'" }.joined(separator: " AND "))),
              COALESCE(completedAt, updatedAt) DESC, id
            LIMIT :limit
            """, arguments: StatementArguments(args))

        let parents = Dictionary(
            uniqueKeysWithValues: try fetch(db, ids: Set(todos.compactMap(\.parentID))).map { ($0.id, $0.title) }
        )
        let projects = Dictionary(
            uniqueKeysWithValues: try Project.fetchAll(db, sql: "SELECT * FROM project").map { ($0.id, $0) }
        )
        return try todos.map { todo in
            SearchHit(
                todo: todo,
                project: todo.projectID.flatMap { projects[$0] },
                parentTitle: todo.parentID.flatMap { parents[$0] },
                excerpt: try excerpt(db, todo, words)
            )
        }
    }

    private static func excerpt(_ db: Database, _ todo: Todo, _ words: [String]) throws -> String? {
        for word in words where todo.title.range(of: word, options: .caseInsensitive) == nil {
            if let line = line(of: todo.notes, having: word) { return line }
            let note = try String.fetchOne(db, sql: """
                SELECT note FROM progress_entry
                WHERE taskID = ? AND note LIKE ? ESCAPE '\\' ORDER BY startedAt DESC LIMIT 1
                """, arguments: [todo.id, likePattern(word)])
            if let line = note.flatMap({ line(of: $0, having: word) }) { return line }
        }
        return nil
    }

    /// The line with the word in it, begun near enough to the word that it is
    /// still on screen when the rest has been cut off.
    private static func line(of text: String, having word: String) -> String? {
        for line in text.split(whereSeparator: \.isNewline) {
            guard let found = line.range(of: word, options: .caseInsensitive) else { continue }
            let lead = line.distance(from: line.startIndex, to: found.lowerBound)
            let from = lead > 28 ? line.index(found.lowerBound, offsetBy: -18) : line.startIndex
            let cut = line[from...].prefix(160).trimmingCharacters(in: .whitespaces)
            return (lead > 28 ? "…" : "") + cut
        }
        return nil
    }

    private static func searchWords(_ text: String) -> [String] {
        text.split(whereSeparator: \.isWhitespace).prefix(8).map(String.init)
    }

    /// One word, anywhere a task says something. The timeline too: "blocked on
    /// the API" is exactly the sort of sentence you go looking for weeks later,
    /// and it lives in a progress entry rather than in the notes. And the names
    /// of its project and tags, as they are typed: `#deep` is only the tag.
    private static func searchClause(_ name: String) -> String {
        """
        (task.title LIKE :\(name) ESCAPE '\\' OR task.notes LIKE :\(name) ESCAPE '\\'
         OR EXISTS (
           SELECT 1 FROM progress_entry sp WHERE sp.taskID = task.id AND sp.note LIKE :\(name) ESCAPE '\\'
         )
         OR EXISTS (
           SELECT 1 FROM project sj WHERE sj.id = task.projectID AND '@' || sj.name LIKE :\(name) ESCAPE '\\'
         )
         OR EXISTS (
           SELECT 1 FROM task_tag st JOIN tag sg ON sg.id = st.tagID
           WHERE st.taskID = task.id AND '#' || sg.name LIKE :\(name) ESCAPE '\\'
         ))
        """
    }

    /// `%` and `_` mean something to `LIKE` and nothing to the person typing.
    private static func likePattern(_ word: String) -> String {
        let plain = word
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "%", with: "\\%")
            .replacingOccurrences(of: "_", with: "\\_")
        return "%\(plain)%"
    }

    // MARK: - Helpers

    private static func tagMap(_ db: Database, taskIDs: some Collection<String>) throws -> [String: [Tag]] {
        guard !taskIDs.isEmpty else { return [:] }
        let rows = try Row.fetchAll(db, sql: """
            SELECT tt.taskID AS taskID, t.*
            FROM task_tag tt
            JOIN tag t ON t.id = tt.tagID
            WHERE tt.taskID IN (\(placeholders(taskIDs.count)))
            ORDER BY t.name COLLATE NOCASE
            """, arguments: StatementArguments(Array(taskIDs)))

        var result: [String: [Tag]] = [:]
        for row in rows {
            let taskID: String = row["taskID"]
            result[taskID, default: []].append(try Tag(row: row))
        }
        return result
    }

    private static func blockMap(_ db: Database, taskIDs: some Collection<String>) throws -> [String: [TimeBlock]] {
        guard !taskIDs.isEmpty else { return [:] }
        let blocks = try TimeBlock.fetchAll(db, sql: """
            SELECT * FROM time_block WHERE taskID IN (\(placeholders(taskIDs.count))) ORDER BY startAt
            """, arguments: StatementArguments(Array(taskIDs)))
        return Dictionary(grouping: blocks, by: \.taskID)
    }
}

/// `?, ?, ?` for an `IN` clause of `count` values.
func placeholders(_ count: Int) -> String {
    Array(repeating: "?", count: count).joined(separator: ", ")
}

extension SidebarSelection {
    var isLogbook: Bool {
        if case .smart(.logbook) = self { return true }
        return false
    }
}
