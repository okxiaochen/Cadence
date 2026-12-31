import Foundation
import GRDB

/// Everything a command needs that is not its own arguments: the database, the
/// clock, and the planning settings.
///
/// Opened lazily, so `cadence --help` and `cadence schema` answer without
/// touching the database at all — which is what lets an agent learn the tool
/// before it has permission to do anything with it.
final class CLIContext {
    let now: Date
    let calendar: Calendar
    private let databasePath: String?
    private var opened: AppDatabase?
    /// Time taken by something that is not a task, within a range. Nil where
    /// there is no telling: a command may not read Apple's calendars. Set on
    /// a server, for what a Mac has told it (`SharedCalendar`).
    var meetings: ((DateInterval) -> [DateInterval])?

    /// `database` is one that is open already, for something that runs many
    /// commands and is not going to open it each time.
    init(now: Date, databasePath: String?, database: AppDatabase? = nil, calendar: Calendar = .current) {
        self.now = now
        opened = database
        self.databasePath = databasePath
        self.calendar = calendar
    }

    /// The app's own database file.
    static var defaultDatabaseURL: URL {
        let support = (try? FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: false
        )) ?? URL(fileURLWithPath: NSHomeDirectory())
            .appendingPathComponent("Library/Application Support")
        return support
            .appendingPathComponent("Cadence", isDirectory: true)
            .appendingPathComponent("cadence.sqlite")
    }

    var resolvedDatabaseURL: URL {
        if let databasePath { return URL(fileURLWithPath: (databasePath as NSString).expandingTildeInPath) }
        if let override = ProcessInfo.processInfo.environment["CADENCE_DB"], !override.isEmpty {
            return URL(fileURLWithPath: (override as NSString).expandingTildeInPath)
        }
        return Self.defaultDatabaseURL
    }

    func database() throws -> AppDatabase {
        if let opened { return opened }
        let url = resolvedDatabaseURL
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        var config = Configuration()
        // The same setting the app opens with, and the reason never to reach
        // for the `sqlite3` CLI: with foreign keys off, deleting a task leaves
        // its tags, blocks and progress entries behind, and the next migration
        // refuses to run over the wreckage.
        config.foreignKeysEnabled = true
        do {
            // A pool, not a queue: the app has the same file open, and WAL is
            // what lets both write without either blocking the other.
            let database = try AppDatabase(DatabasePool(path: url.path, configuration: config))
            opened = database
            return database
        } catch {
            throw CLIError.failure(
                "Could not open \(url.path): \(error.localizedDescription)",
                hint: "Pass --db to point somewhere else, or set CADENCE_DB."
            )
        }
    }

    func read<T>(_ work: (Database) throws -> T) throws -> T {
        try database().writer.read(work)
    }

    /// Every write goes through one transaction, so one command is one step —
    /// the same property `AppModel.mutate` gives an action inside the app.
    func write<T>(_ work: (Database) throws -> T) throws -> T {
        try database().writer.write(work)
    }

    /// Where the planning settings live.
    ///
    /// `CADENCE_DEFAULTS_SUITE` exists for the same reason `CADENCE_DB` does:
    /// `cadence config set` writes to the app's real preferences, so a test
    /// calling it would reach straight into the user's working hours. Unset,
    /// this is the app's own domain, which is the point — a change made here
    /// has to show up in Settings.
    static var defaultsSuiteName: String {
        let override = ProcessInfo.processInfo.environment["CADENCE_DEFAULTS_SUITE"]
        guard let override, !override.isEmpty else { return PlanningPreferences.suiteName }
        return override
    }

    static var defaults: UserDefaults? { UserDefaults(suiteName: defaultsSuiteName) }

    /// The planning settings as the app has them.
    private(set) lazy var planning: PlanningPreferences = {
        guard let defaults = Self.defaults else { return PlanningPreferences() }
        return PlanningPreferences(defaults)
    }()
}
