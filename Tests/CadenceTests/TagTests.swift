import XCTest
import GRDB
@testable import Cadence

/// Making a tag from the task that made you think of it.
///
/// Until this existed the set of tags looked closed from the inspector: you
/// could tick an existing one and nothing else, while the only ways to make a
/// new one were quick capture's `#tag` and the assistant.
@MainActor
final class TagTests: XCTestCase {

    private var database: AppDatabase!
    private var model: AppModel!
    private var undo: UndoManager!

    override func setUp() async throws {
        database = try AppDatabase.inMemory()
        model = AppModel(database: database)
        undo = UndoManager()
        undo.groupsByEvent = false
        model.undoManager = undo
    }

    override func tearDown() async throws {
        model = nil
        database = nil
        undo = nil
    }

    // MARK: - Helpers

    /// Its own undo group, the way the run loop opens one per user action.
    private func addTag(_ name: String, to id: String) {
        undo.beginUndoGrouping()
        defer { undo.endUndoGrouping() }
        model.addTag(named: name, to: [id])
    }

    private func makeTodo(_ title: String) throws -> String {
        let todo = Todo(title: title)
        try database.writer.write { db in try TodoRepository.insert(db, todo) }
        return todo.id
    }

    private func tagNames(on id: String) throws -> [String] {
        try database.writer.read { db in
            try String.fetchAll(db, sql: """
                SELECT t.name FROM tag t
                JOIN task_tag tt ON tt.tagID = t.id
                WHERE tt.taskID = ?
                ORDER BY t.name COLLATE NOCASE
                """, arguments: [id])
        }
    }

    private var tagCount: Int {
        get throws {
            try database.writer.read { db in
                try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM tag") ?? 0
            }
        }
    }

    // MARK: -

    func testANameNobodyHasUsedBecomesATagAndLandsOnTheTask() async throws {
        let id = try makeTodo("Rewrite the feed")

        addTag("plumbing", to: id)

        XCTAssertEqual(try tagNames(on: id), ["plumbing"])
        XCTAssertEqual(try tagCount, 1)
    }

    /// The reason this goes through `findOrCreateTag` rather than inserting:
    /// typing a tag you already have must not leave you with two of it.
    func testAnExistingNameAttachesRatherThanDuplicating() async throws {
        let first = try makeTodo("One")
        let second = try makeTodo("Two")

        addTag("Deep", to: first)
        addTag("deep", to: second)

        XCTAssertEqual(try tagCount, 1, "case alone must not make a second tag")
        XCTAssertEqual(try tagNames(on: first), ["Deep"])
        XCTAssertEqual(try tagNames(on: second), ["Deep"])
    }

    func testAddingTheSameTagTwiceIsNotTwoOfIt() async throws {
        let id = try makeTodo("Rewrite the feed")

        addTag("plumbing", to: id)
        addTag("plumbing", to: id)

        XCTAssertEqual(try tagNames(on: id), ["plumbing"])
    }

    func testBlankAndWhitespaceNamesDoNothing() async throws {
        let id = try makeTodo("Rewrite the feed")

        addTag("", to: id)
        addTag("   ", to: id)

        XCTAssertEqual(try tagNames(on: id), [])
        XCTAssertEqual(try tagCount, 0)
    }

    func testTheNameIsTrimmedRatherThanStoredWithItsSpaces() async throws {
        let id = try makeTodo("Rewrite the feed")

        addTag("  plumbing  ", to: id)

        XCTAssertEqual(try tagNames(on: id), ["plumbing"])
    }

    /// Creating the tag and attaching it is one action, so it has to be one
    /// undo — two `mutate` calls would make typing a tag name take two ⌘Z.
    func testCreatingAndAttachingIsASingleUndoStep() async throws {
        let id = try makeTodo("Rewrite the feed")

        addTag("plumbing", to: id)
        XCTAssertEqual(try tagNames(on: id), ["plumbing"])

        undo.undo()

        XCTAssertEqual(try tagNames(on: id), [], "one ⌘Z should take the tag off")
    }
}
