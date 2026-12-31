#if canImport(AppKit)
import AppKit
#endif
import Foundation
import GRDB

/// Notices when something outside this process has written to the database.
///
/// GRDB's `ValueObservation` is per-connection: it hears about writes made
/// through the pool it was started on and nothing else. The `cadence` command
/// is a separate process with its own connection, so without this the app
/// shows a list that no longer matches the database — and an agent that filed
/// three tasks looks, from the window, like it did nothing at all. Being told
/// "it worked" by a tool while the screen disagrees is worse than an error.
///
/// Polling `PRAGMA data_version` is how SQLite answers this: the value changes
/// when another *connection* has committed. Note connection, not process — a
/// `DatabasePool` holds a writer plus several readers, so to the reader doing
/// the asking the pool's own writer counts as somebody else, and the app's own
/// edits come back as changes to reload from.
///
/// Filtering those out was tried and removed, because every way of doing it is
/// worse than the thing it fixes. Counting our own commits and subtracting
/// needs `data_version` to move by exactly one per commit, which SQLite
/// documents as "changes" and does not promise; and refreshing the baseline
/// after each local commit races with an external one landing in between,
/// which silently drops a real notification. A test for the subtracting
/// version caught it swallowing exactly that.
///
/// So every change reloads. It is idempotent, it is at most once every two
/// seconds, and local writes are user-paced rather than per-keystroke — the
/// notes field is already debounced and the title commits on submit. Spending
/// a handful of indexed queries beats showing somebody a list that is quietly
/// wrong.
///
/// A file-system watch on the `-wal` was tried first and is the obvious
/// approach; it is wrong twice over. The WAL is replaced on checkpoint, which
/// invalidates the descriptor, and it is written during our own commits too —
/// with no way at all to tell whose write it was.
@MainActor
final class ExternalChangeWatch {
    private let database: AppDatabase
    private let onChange: () -> Void
    private var timer: DispatchSourceTimer?
    private var lastSeenVersion: Int64?

    /// How often to ask while the app is in front.
    ///
    /// Two seconds, not two hundred milliseconds: this exists so a list catches
    /// up with a command somebody ran in a terminal, which is a human-paced
    /// event. Faster would only spend battery being early for nobody.
    private static let activeInterval: DispatchTimeInterval = .seconds(2)

    /// And while it is not. The menu bar's count is on screen even when the app
    /// is behind everything else, so this slows down rather than stopping —
    /// a status item quietly reporting yesterday's number is the failure this
    /// whole type exists to prevent.
    private static let backgroundInterval: DispatchTimeInterval = .seconds(15)

    private var activationObservers: [NSObjectProtocol] = []

    init(database: AppDatabase, onChange: @escaping () -> Void) {
        self.database = database
        self.onChange = onChange
        lastSeenVersion = try? Self.dataVersion(database)
        observeActivation()
    }

    /// Starts polling, and checks once immediately — the app may have been
    /// behind another window for hours while commands were run.
    func resume() {
        start(interval: Self.activeInterval)
    }

    func suspend() {
        start(interval: Self.backgroundInterval)
    }

    private func start(interval: DispatchTimeInterval) {
        timer?.cancel()
        check()

        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + interval, repeating: interval)
        timer.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.check() }
        }
        timer.resume()
        self.timer = timer
    }

    /// The watch drives its own cadence rather than being told when to by a
    /// view, for a reason the old detail panel learned the hard way: a view's
    /// lifecycle is not the app's. SwiftUI stops running the tasks in
    /// a minimised window, and a list that stops refreshing when you minimise
    /// the window is exactly the stale-data bug this prevents.
    private func observeActivation() {
        #if canImport(AppKit)
        let center = NotificationCenter.default
        activationObservers = [
            center.addObserver(
                forName: NSApplication.didBecomeActiveNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.resume() }
            },
            center.addObserver(
                forName: NSApplication.didResignActiveNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.suspend() }
            }
        ]
        #endif
    }

    deinit {
        timer?.cancel()
        for observer in activationObservers { NotificationCenter.default.removeObserver(observer) }
    }

    private func check() {
        guard let version = try? Self.dataVersion(database) else { return }
        defer { lastSeenVersion = version }
        guard let last = lastSeenVersion, last != version else { return }
        onChange()
    }

    private static func dataVersion(_ database: AppDatabase) throws -> Int64 {
        try database.writer.read { db in
            try Int64.fetchOne(db, sql: "PRAGMA data_version") ?? 0
        }
    }
}
