import XCTest
import GRDB
@testable import Cadence

/// The app and the `cadence` command are two processes on one file. GRDB's
/// `ValueObservation` only hears the connection it was started on, so these
/// use two `AppDatabase` instances over the same path — which is the same
/// situation, minus the fork.
@MainActor
final class ExternalChangeWatchTests: XCTestCase {

    private var folder: URL!
    private var path: String!

    override func setUp() async throws {
        folder = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("cadence-watch-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        path = folder.appendingPathComponent("test.sqlite").path
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: folder)
    }

    private func open() throws -> AppDatabase {
        var config = Configuration()
        config.foreignKeysEnabled = true
        return try AppDatabase(DatabasePool(path: path, configuration: config))
    }

    func testAWriteFromAnotherConnectionIsNoticed() async throws {
        let mine = try open()
        let theirs = try open()

        var fired = 0
        let watch = ExternalChangeWatch(database: mine) { fired += 1 }

        try await theirs.writer.write { db in
            _ = try TodoRepository.insert(db, Todo(title: "Filed from a command"))
        }

        watch.resume()
        XCTAssertEqual(fired, 1, "the app has to notice what the command wrote")
    }

    /// The app's own writes come back too, because a `DatabasePool`'s writer
    /// is "another connection" to its readers and SQLite offers nothing finer.
    /// Asserted rather than merely tolerated: the two attempts at filtering
    /// them both broke something worse — see the type's own notes — so this is
    /// the behaviour, not an accident waiting to be tidied up.
    func testOurOwnWritesComeBackToo() async throws {
        let mine = try open()

        var fired = 0
        let watch = ExternalChangeWatch(database: mine) { fired += 1 }
        watch.resume()
        fired = 0

        try await mine.writer.write { db in
            _ = try TodoRepository.insert(db, Todo(title: "Typed in the app"))
        }

        watch.resume()
        XCTAssertEqual(fired, 1)
    }

    func testNothingChangingReportsNothing() async throws {
        let mine = try open()
        let theirs = try open()
        try await theirs.writer.write { db in
            _ = try TodoRepository.insert(db, Todo(title: "Before"))
        }

        var fired = 0
        let watch = ExternalChangeWatch(database: mine) { fired += 1 }
        watch.resume()
        watch.resume()
        watch.resume()

        XCTAssertEqual(fired, 0, "a quiet database must not keep reloading the window")
    }

    /// The case that must never regress: an external write is still noticed
    /// when the app wrote in the same window. Filtering local writes out by
    /// counting them made this fail — it skipped the reload entirely.
    func testAMixOfLocalAndExternalWritesReloads() async throws {
        let mine = try open()
        let theirs = try open()

        var fired = 0
        let watch = ExternalChangeWatch(database: mine) { fired += 1 }
        watch.resume()
        fired = 0

        try await mine.writer.write { db in
            _ = try TodoRepository.insert(db, Todo(title: "Typed in the app"))
        }
        try await theirs.writer.write { db in
            _ = try TodoRepository.insert(db, Todo(title: "Filed from a command"))
        }

        watch.resume()
        XCTAssertEqual(fired, 1, "the ambiguous case has to reload, not skip")
    }

    /// Suspending is a slower cadence, not a stop. The menu bar's count is
    /// visible with the app behind everything else, and a status item quietly
    /// reporting yesterday's number is the failure the watch exists to prevent.
    func testSuspendingStillNoticesChanges() async throws {
        let mine = try open()
        let theirs = try open()

        var fired = 0
        let watch = ExternalChangeWatch(database: mine) { fired += 1 }
        watch.resume()
        fired = 0

        try await theirs.writer.write { db in
            _ = try TodoRepository.insert(db, Todo(title: "While in the background"))
        }
        watch.suspend()

        XCTAssertEqual(fired, 1)
    }
}
