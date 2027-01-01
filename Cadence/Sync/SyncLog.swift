import Foundation
import GRDB

/// What has changed in this database, for another copy of it to be told.
///
/// Written by triggers and not by the code that makes the changes, because
/// there are two programs that make them — the app and the `cadence` command —
/// and only the database sees both. One row per row, not one per change: it is
/// the latest state that travels, so a task renamed five times is sent once
/// and the log is never longer than the data it is about.
enum SyncLog {

    struct Table {
        var name: String
        /// The columns that travel. Not `externalEventID`: that is where *this*
        /// Mac's calendar put the event, and means nothing anywhere else.
        var columns: [String]
        var key: [String] = ["id"]
    }

    /// Parents before children.
    static let tables: [Table] = [
        Table(name: "project", columns: ["id", "name", "colorHex", "symbolName", "sortOrder", "archivedAt"]),
        Table(name: "tag", columns: ["id", "name", "colorHex"]),
        Table(name: "task", columns: [
            "id", "title", "notes", "status", "priority", "estimateMinutes", "projectID", "parentID",
            "dueAt", "deferAt", "sortOrder", "createdAt", "updatedAt", "completedAt", "externalID",
            "repeatRule", "repeatDay"
        ]),
        Table(name: "task_tag", columns: ["taskID", "tagID"], key: ["taskID", "tagID"]),
        Table(name: "time_block", columns: ["id", "taskID", "startAt", "endAt", "isAllDay", "source", "createdAt"]),
        Table(name: "progress_entry", columns: ["id", "taskID", "kind", "note", "startedAt", "endedAt", "createdAt"])
    ]

    static func table(_ name: String) -> Table? { tables.first { $0.name == name } }

    /// Columns that came after `v16_sync`, each with a migration of its own to
    /// put it in the trigger. That one runs before they exist.
    private static let since16: Set<String> = ["repeatRule", "repeatDay"]

    private static let quiet = "(SELECT applying FROM sync_state) = 0"

    /// A later edit is always the later edit, whatever two clocks say:
    /// changing a row you can see beats what you saw.
    private static func note(_ table: Table, _ row: String, deleted: Int) -> String {
        let key = table.key.map { "\(row).\($0)" }.joined(separator: " || '/' || ")
        return """
            UPDATE sync_state SET seq = seq + 1;
            INSERT INTO sync_row (tbl, key, seq, changedAt, deleted)
            VALUES ('\(table.name)', \(key), (SELECT seq FROM sync_state),
                    CAST((julianday('now') - 2440587.5) * 86400000 AS INTEGER), \(deleted))
            ON CONFLICT (tbl, key) DO UPDATE SET
              seq = excluded.seq,
              changedAt = max(excluded.changedAt, sync_row.changedAt + 1),
              deleted = excluded.deleted,
              mergedInto = NULL;
            """
    }

    private static func updateTrigger(_ table: Table, _ columns: [String]) -> String {
        """
        CREATE TRIGGER sync_\(table.name)_update AFTER UPDATE ON \(table.name)
        WHEN \(quiet) AND (\(columns.map { "OLD.\($0) IS NOT NEW.\($0)" }.joined(separator: " OR ")))
        BEGIN \(note(table, "NEW", deleted: 0)) END;
        """
    }

    /// `v17_repeat`.
    static func migrateRepeat(_ db: Database) throws {
        let task = table("task")!
        try db.execute(sql: "DROP TRIGGER sync_task_update")
        try db.execute(sql: updateTrigger(task, task.columns))
        // A server may have been sending these for a while to a copy that had
        // nowhere to put them. Heard again from the start, they are taken;
        // not heard, the next edit here would send back that there are none.
        try db.execute(sql: "UPDATE sync_state SET pulled = 0")
    }

    /// `v16_sync`. As shipped, so not to be edited: see `AppDatabase.migrator`.
    static func migrate(_ db: Database) throws {
        try db.execute(sql: """
            CREATE TABLE sync_row (
              tbl        TEXT NOT NULL,
              key        TEXT NOT NULL,
              seq        INTEGER NOT NULL,
              changedAt  INTEGER NOT NULL,
              deleted    INTEGER NOT NULL DEFAULT 0,
              mergedInto TEXT,
              PRIMARY KEY (tbl, key)
            ) WITHOUT ROWID;
            CREATE INDEX idx_sync_row_seq ON sync_row(seq);
            CREATE TABLE sync_state (
              id       INTEGER PRIMARY KEY CHECK (id = 1),
              copyID   TEXT NOT NULL,
              seq      INTEGER NOT NULL DEFAULT 0,
              applying INTEGER NOT NULL DEFAULT 0,
              peerID   TEXT,
              pulled   INTEGER NOT NULL DEFAULT 0,
              pushed   INTEGER NOT NULL DEFAULT 0
            );
            """)
        try db.execute(sql: "INSERT INTO sync_state (id, copyID) VALUES (1, ?)", arguments: [UUID().uuidString])

        for table in tables {
            // Everything already here, as older than any change made since.
            let key = table.key.joined(separator: " || '/' || ")
            try db.execute(sql: """
                INSERT INTO sync_row (tbl, key, seq, changedAt)
                SELECT '\(table.name)', \(key), 1, 0 FROM \(table.name)
                """)

            try db.execute(sql: """
                CREATE TRIGGER sync_\(table.name)_insert AFTER INSERT ON \(table.name) WHEN \(quiet)
                BEGIN \(note(table, "NEW", deleted: 0)) END;
                \(updateTrigger(table, table.columns.filter { !since16.contains($0) }))
                CREATE TRIGGER sync_\(table.name)_delete AFTER DELETE ON \(table.name) WHEN \(quiet)
                BEGIN \(note(table, "OLD", deleted: 1)) END;
                """)
        }
        try db.execute(sql: "UPDATE sync_state SET seq = 1")
    }

    /// How far this copy has got with the server it follows. In the database
    /// rather than beside it, so that a database put back from a backup comes
    /// with the place it had reached.
    struct Place: Equatable {
        /// Which copy the server is. A different answer is a different server.
        var peerID: String?
        /// The server's count, as of what has been taken in from it.
        var pulled: Int64
        /// Our own count, as of what it has been sent.
        var pushed: Int64
    }

    static func place(_ db: Database) throws -> Place {
        let row = try Row.fetchOne(db, sql: "SELECT peerID, pulled, pushed FROM sync_state")
        return Place(peerID: row?["peerID"], pulled: row?["pulled"] ?? 0, pushed: row?["pushed"] ?? 0)
    }

    static func setPlace(_ db: Database, _ place: Place) throws {
        try db.execute(
            sql: "UPDATE sync_state SET peerID = ?, pulled = ?, pushed = ?",
            arguments: [place.peerID, place.pulled, place.pushed]
        )
    }

    // MARK: - Reading

    static func seq(_ db: Database) throws -> Int64 {
        try Int64.fetchOne(db, sql: "SELECT seq FROM sync_state") ?? 0
    }

    static func copyID(_ db: Database) throws -> String {
        try String.fetchOne(db, sql: "SELECT copyID FROM sync_state") ?? ""
    }

    /// Everything that has changed here since `since`, as it stands now.
    static func changes(_ db: Database, since: Int64) throws -> [SyncChange] {
        let logged = try Row.fetchAll(
            db, sql: "SELECT tbl, key, changedAt, deleted FROM sync_row WHERE seq > ?", arguments: [since]
        )
        return try logged.compactMap { try change(db, $0) }
    }

    /// One row as it stands, or nothing if it was never here.
    static func current(_ db: Database, table: String, key: String) throws -> SyncChange? {
        try Row.fetchOne(
            db, sql: "SELECT tbl, key, changedAt, deleted FROM sync_row WHERE tbl = ? AND key = ?",
            arguments: [table, key]
        ).flatMap { try change(db, $0) }
    }

    private static func change(_ db: Database, _ entry: Row) throws -> SyncChange? {
        guard let table = table(entry["tbl"]) else { return nil }
        var change = SyncChange(table: table.name, key: entry["key"], changedAt: entry["changedAt"], values: nil)
        if entry["deleted"] == false {
            guard let row = try row(db, table, key: change.key) else { return nil }
            change.values = Dictionary(
                uniqueKeysWithValues: table.columns.map { ($0, SyncValue(row[$0] as DatabaseValue)) }
            )
        }
        return change
    }

    static func row(_ db: Database, _ table: Table, key: String) throws -> Row? {
        try Row.fetchOne(
            db,
            sql: "SELECT * FROM \(table.name) WHERE \(match(table))",
            arguments: StatementArguments(parts(table, key))
        )
    }

    static func match(_ table: Table) -> String { table.key.map { "\($0) = ?" }.joined(separator: " AND ") }

    static func parts(_ table: Table, _ key: String) -> [String] {
        table.key.count == 1 ? [key] : key.split(separator: "/", maxSplits: 1).map(String.init)
    }

    /// As if everything here had just been changed, without claiming it was:
    /// what a server that has never heard of this copy has to be sent.
    static func offerEverything(_ db: Database) throws {
        try db.execute(sql: "UPDATE sync_state SET seq = seq + 1")
        try db.execute(sql: "UPDATE sync_row SET seq = (SELECT seq FROM sync_state)")
    }
}

/// One row as it is now, or the fact that it is gone.
struct SyncChange: Codable, Equatable {
    var table: String
    var key: String
    /// Milliseconds since 1970, by the clock of whoever made the change.
    var changedAt: Int64
    /// Nothing for a row that was deleted.
    var values: [String: SyncValue]?

    var id: String { table + "/" + key }

    /// Whether this is what to keep, of the two. The later one; and of two
    /// made in the same millisecond, whichever both copies will agree on.
    func beats(_ other: SyncChange) -> Bool {
        changedAt != other.changedAt ? changedAt > other.changedAt : rank > other.rank
    }

    private var rank: String {
        guard let values else { return "" }
        return values.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value.canonical)" }.joined(separator: "\n")
    }
}

/// A value as SQLite holds it. Dates travel as the text they are stored as, so
/// nothing is parsed on the way and nothing can be rounded.
enum SyncValue: Codable, Equatable {
    case null
    case integer(Int64)
    case real(Double)
    case text(String)

    init(_ value: DatabaseValue) {
        switch value.storage {
        case .int64(let value): self = .integer(value)
        case .double(let value): self = .real(value)
        case .string(let value): self = .text(value)
        case .null, .blob: self = .null
        }
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let value = try? container.decode(Int64.self) {
            self = .integer(value)
        } else if let value = try? container.decode(Double.self) {
            self = .real(value)
        } else {
            self = .text(try container.decode(String.self))
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null: try container.encodeNil()
        case .integer(let value): try container.encode(value)
        case .real(let value): try container.encode(value)
        case .text(let value): try container.encode(value)
        }
    }

    var databaseValue: DatabaseValue {
        switch self {
        case .null: .null
        case .integer(let value): value.databaseValue
        case .real(let value): value.databaseValue
        case .text(let value): value.databaseValue
        }
    }

    /// 1000 and 1000.0 are one number: which of them a value is depends on
    /// whether it has been through JSON.
    var canonical: String {
        switch self {
        case .null: "-"
        case .integer(let value): "n\(Double(value))"
        case .real(let value): "n\(value)"
        case .text(let value): "t" + value
        }
    }

    var text: String? { if case .text(let value) = self { value } else { nil } }
}
