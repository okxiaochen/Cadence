import Foundation
import GRDB

/// Taking in what another copy changed.
///
/// Rows are compared one at a time and the later change stands. That is
/// enough for a person with several devices, who is rarely in two places at
/// once — but rows are not independent, and two copies that were each correct
/// can add up to something neither would allow: a block for a task the other
/// has deleted, two blocks for one task, two tags with one name. `settle` puts
/// those right afterwards, by the same rules the app keeps.
///
/// What `settle` changes is an ordinary change, and travels like one. It
/// decides from what is in the rows and never from which copy it is, so two
/// copies repairing the same thing repair it the same way.
enum SyncMerge {

    /// Applies `changes`, and returns the keys of those that were taken.
    ///
    /// `relaying` is a server's side of it: what it is told has to be passed
    /// on to the other copies. A Mac has nobody to pass it on to, and saying
    /// it had changed would send it straight back.
    @discardableResult
    static func apply(_ db: Database, _ changes: [SyncChange], relaying: Bool) throws -> Set<String> {
        guard !changes.isEmpty else { return [] }
        try db.execute(sql: "PRAGMA defer_foreign_keys = ON")
        try db.execute(sql: "UPDATE sync_state SET applying = 1")

        let order = Dictionary(uniqueKeysWithValues: SyncLog.tables.enumerated().map { ($1.name, $0) })
        let known = changes.filter { order[$0.table] != nil }
        let arriving = known.filter { $0.values != nil }.sorted { order[$0.table]! < order[$1.table]! }
        let leaving = known.filter { $0.values == nil }.sorted { order[$0.table]! > order[$1.table]! }

        var taken = Set<String>()
        var touchedTasks = Set<String>()
        for change in arriving + leaving {
            if let mine = try SyncLog.current(db, table: change.table, key: change.key), !change.beats(mine) { continue }
            guard let table = SyncLog.table(change.table) else { continue }

            // A block or a tag going away touches the task it was on, which
            // the change itself no longer says.
            if let task = try owner(db, table, change) { touchedTasks.insert(task) }
            var kept = change
            var news = relaying
            if let values = change.values {
                switch try put(db, table, key: change.key, values) {
                case .asSent: break
                // Not what was sent, so whoever sent it has to hear.
                case .altered: kept.changedAt += 1; news = true
                case .elsewhere: kept.changedAt += 1; kept.values = nil; news = true
                }
            } else {
                try remove(db, table, key: change.key)
            }
            try note(db, kept, relaying: news)
            taken.insert(change.id)
        }

        try db.execute(sql: "UPDATE sync_state SET applying = 0")
        if !taken.isEmpty { try settle(db, tasks: touchedTasks) }
        return taken
    }

    private static func owner(_ db: Database, _ table: SyncLog.Table, _ change: SyncChange) throws -> String? {
        switch table.name {
        case "task": return change.key
        case "time_block", "progress_entry":
            if let task = change.values?["taskID"]?.text { return task }
            return try String.fetchOne(db, sql: "SELECT taskID FROM \(table.name) WHERE id = ?", arguments: [change.key])
        default: return nil
        }
    }

    private static func note(_ db: Database, _ change: SyncChange, relaying: Bool) throws {
        if relaying { try db.execute(sql: "UPDATE sync_state SET seq = seq + 1") }
        try db.execute(sql: """
            INSERT INTO sync_row (tbl, key, seq, changedAt, deleted)
            VALUES (?, ?, \(relaying ? "(SELECT seq FROM sync_state)" : "0"), ?, ?)
            ON CONFLICT (tbl, key) DO UPDATE SET
              seq = excluded.seq, changedAt = excluded.changedAt, deleted = excluded.deleted, mergedInto = NULL
            """, arguments: [change.table, change.key, change.changedAt, change.values == nil])
    }

    private enum Outcome { case asSent, altered, elsewhere }

    private static func put(
        _ db: Database, _ table: SyncLog.Table, key: String, _ values: [String: SyncValue]
    ) throws -> Outcome {
        var values = values
        var outcome = Outcome.asSent
        // Columns this version has never heard of stay behind; one it has and
        // the sender did not keeps what is here.
        let columns = table.columns.filter { values[$0] != nil }

        switch table.name {
        case "tag":
            // The name is taken by a tag of another copy's own. In under a
            // name nobody can type, for `settle` to make one of the two.
            if let name = values["name"]?.text,
               try String.fetchOne(db, sql: "SELECT id FROM tag WHERE name = ? AND id <> ?", arguments: [name, key]) != nil {
                values["name"] = .text(name + separator + key)
            }
        case "task":
            if let external = values["externalID"]?.text,
               try String.fetchOne(db, sql: "SELECT id FROM task WHERE externalID = ? AND id <> ?", arguments: [external, key]) != nil {
                values["externalID"] = .null
                outcome = .altered
            }
        case "task_tag":
            if let tag = values["tagID"]?.text, let kept = try mergedTag(db, tag) {
                // Put on a tag that has since become part of another one. It
                // goes on that one, as a change like any other.
                try db.execute(sql: "UPDATE sync_state SET applying = 0")
                defer { try? db.execute(sql: "UPDATE sync_state SET applying = 1") }
                try db.execute(
                    sql: "INSERT OR IGNORE INTO task_tag (taskID, tagID) VALUES (?, ?)",
                    arguments: [values["taskID"]!.databaseValue, kept]
                )
                return .elsewhere
            }
        default: break
        }

        let updates = columns.filter { !table.key.contains($0) }
        let conflict = updates.isEmpty
            ? "DO NOTHING"
            : "DO UPDATE SET " + updates.map { "\($0) = excluded.\($0)" }.joined(separator: ", ")
        try db.execute(
            sql: """
                INSERT INTO \(table.name) (\(columns.joined(separator: ", ")))
                VALUES (\(placeholders(columns.count)))
                ON CONFLICT (\(table.key.joined(separator: ", "))) \(conflict)
                """,
            arguments: StatementArguments(columns.map { values[$0]!.databaseValue })
        )
        return outcome
    }

    private static func remove(_ db: Database, _ table: SyncLog.Table, key: String) throws {
        // The rows under it are left for `settle`, or for changes of their
        // own: a cascade would run with the triggers told to look away, and
        // what it removed would be news to nobody.
        if table.name == "task" {
            try db.execute(sql: "UPDATE sync_state SET applying = 0")
            defer { try? db.execute(sql: "UPDATE sync_state SET applying = 1") }
            try db.execute(sql: "DELETE FROM task WHERE id = ?", arguments: [key])
            return
        }
        if table.name == "project" || table.name == "tag" {
            try db.execute(sql: "UPDATE sync_state SET applying = 0")
            defer { try? db.execute(sql: "UPDATE sync_state SET applying = 1") }
            try db.execute(sql: "DELETE FROM \(table.name) WHERE id = ?", arguments: [key])
            return
        }
        try db.execute(
            sql: "DELETE FROM \(table.name) WHERE \(SyncLog.match(table))",
            arguments: StatementArguments(SyncLog.parts(table, key))
        )
    }

    // MARK: - What rows owe each other

    private static let separator = "\u{1}"

    private static func mergedTag(_ db: Database, _ id: String) throws -> String? {
        var id = id
        var kept: String?
        // A tag merged into one that was itself merged later.
        for _ in 0..<8 {
            guard let next = try String.fetchOne(
                db, sql: "SELECT mergedInto FROM sync_row WHERE tbl = 'tag' AND key = ? AND mergedInto IS NOT NULL",
                arguments: [id]
            ) else { break }
            kept = next
            id = next
        }
        return kept
    }

    private static func settle(_ db: Database, tasks: Set<String>) throws {
        try mergeTags(db)

        // Under something that is gone. A task was typed by somebody, so it
        // comes out from under and stays; the rest means nothing on its own.
        try db.execute(sql: """
            UPDATE task SET parentID = NULL
            WHERE parentID IS NOT NULL AND parentID NOT IN (SELECT id FROM task)
            """)
        try db.execute(sql: """
            UPDATE task SET projectID = NULL
            WHERE projectID IS NOT NULL AND projectID NOT IN (SELECT id FROM project)
            """)
        for table in ["time_block", "progress_entry"] {
            try db.execute(sql: "DELETE FROM \(table) WHERE taskID NOT IN (SELECT id FROM task)")
        }
        try db.execute(sql: """
            DELETE FROM task_tag
            WHERE taskID NOT IN (SELECT id FROM task) OR tagID NOT IN (SELECT id FROM tag)
            """)

        for task in tasks.sorted() {
            // One task, one block: the one placed last.
            let blocks = try Row.fetchAll(db, sql: """
                SELECT b.id, b.startAt, b.endAt, b.isAllDay FROM time_block b
                LEFT JOIN sync_row s ON s.tbl = 'time_block' AND s.key = b.id
                WHERE b.taskID = ? ORDER BY s.changedAt DESC, b.id
                """, arguments: [task])
            for extra in blocks.dropFirst() {
                try db.execute(sql: "DELETE FROM time_block WHERE id = ?", arguments: [extra["id"] as String])
            }
            // And its date and estimate are the block's.
            if let block = blocks.first, let start = Date.fromDatabaseValue(block["startAt"]),
               let end = Date.fromDatabaseValue(block["endAt"]) {
                let minutes = Int((end.timeIntervalSince(start) / 60).rounded())
                try db.execute(sql: """
                    UPDATE task SET dueAt = ?, estimateMinutes = ? WHERE id = ?
                      AND (dueAt IS NOT ? OR estimateMinutes IS NOT ?)
                    """, arguments: [
                        block["startAt"] as DatabaseValue, minutes, task,
                        block["startAt"] as DatabaseValue, minutes
                    ])
            }
            // One clock on a task at a time: the one started first.
            let running = try String.fetchAll(db, sql: """
                SELECT id FROM progress_entry WHERE taskID = ? AND kind = 'session' AND endedAt IS NULL
                ORDER BY startedAt, id
                """, arguments: [task])
            for extra in running.dropFirst() {
                try db.execute(sql: "DELETE FROM progress_entry WHERE id = ?", arguments: [extra])
            }
        }
    }

    /// Two copies each made a tag called "work". It is one tag.
    private static func mergeTags(_ db: Database) throws {
        let held = try Row.fetchAll(
            db, sql: "SELECT id, name FROM tag WHERE instr(name, ?) > 0", arguments: [separator]
        )
        for row in held {
            let id: String = row["id"]
            let name = (row["name"] as String).components(separatedBy: separator)[0]
            guard let other = try String.fetchOne(
                db, sql: "SELECT id FROM tag WHERE name = ? AND id <> ?", arguments: [name, id]
            ) else {
                try db.execute(sql: "UPDATE tag SET name = ? WHERE id = ?", arguments: [name, id])
                continue
            }
            // The smaller id, so that both copies choose the same one.
            let (kept, gone) = id < other ? (id, other) : (other, id)
            try db.execute(
                sql: "INSERT OR IGNORE INTO task_tag (taskID, tagID) SELECT taskID, ? FROM task_tag WHERE tagID = ?",
                arguments: [kept, gone]
            )
            try db.execute(sql: "DELETE FROM tag WHERE id = ?", arguments: [gone])
            try db.execute(sql: "UPDATE tag SET name = ? WHERE id = ? AND name <> ?", arguments: [name, kept, name])
            try db.execute(
                sql: "UPDATE sync_row SET mergedInto = ? WHERE tbl = 'tag' AND key = ?", arguments: [kept, gone]
            )
        }
    }
}
