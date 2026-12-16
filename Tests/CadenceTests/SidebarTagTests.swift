import XCTest
import GRDB
@testable import Cadence

/// Making and removing tags from the sidebar.
///
/// Projects had New, Rename and Delete there; tags had Delete alone, and the
/// section was hidden entirely until a tag existed — so the one place you
/// would look to make your first tag was the one place that denied tags were
/// a thing.
@MainActor
final class SidebarTagTests: XCTestCase {

    private var database: AppDatabase!
    private var model: AppModel!

    override func setUpWithError() throws {
        database = try AppDatabase.inMemory()
        model = AppModel(database: database)
    }

    override func tearDown() {
        model = nil
        database = nil
    }

    private func tags() throws -> [Tag] {
        try database.writer.read { db in try CatalogRepository.tags(db) }
    }

    private func tagIDs(of taskID: String) throws -> [String] {
        try database.writer.read { db in
            try String.fetchAll(db, sql: "SELECT tagID FROM task_tag WHERE taskID = ?", arguments: [taskID])
        }
    }

    // MARK: - Making one

    func testANewTagKeepsTheColourYouPicked() throws {
        let id = try XCTUnwrap(model.createTag(name: "deep work", colorHex: "#FF0000"))
        let tag = try XCTUnwrap(try tags().first { $0.id == id })
        XCTAssertEqual(tag.name, "deep work")
        XCTAssertEqual(tag.colorHex, "#FF0000")
    }

    func testCaptureStillGetsAColourChosenForIt() throws {
        let id = try XCTUnwrap(model.createTag(name: "from capture"))
        let tag = try XCTUnwrap(try tags().first { $0.id == id })
        XCTAssertTrue(Palette.choices.contains(tag.colorHex))
    }

    func testAnExistingTagIsNotRecolouredOrDuplicated() throws {
        let first = try XCTUnwrap(model.createTag(name: "Deep", colorHex: "#111111"))
        let again = try XCTUnwrap(model.createTag(name: "deep", colorHex: "#222222"))

        XCTAssertEqual(first, again, "same tag, whatever the capitals")
        XCTAssertEqual(try tags().count, 1)
        XCTAssertEqual(try tags().first?.colorHex, "#111111", "you asked for that tag, not a new look")
    }

    // MARK: - Removing one

    func testDeletingATagClearsItFromEveryTaskThatHadIt() throws {
        let tagged = try database.writer.write { db in
            try TodoRepository.insert(db, Todo(title: "tagged"))
        }
        let also = try database.writer.write { db in
            try TodoRepository.insert(db, Todo(title: "also tagged"))
        }
        let id = try XCTUnwrap(model.createTag(name: "doomed"))
        let keeper = try XCTUnwrap(model.createTag(name: "kept"))
        try database.writer.write { db in
            try TodoRepository.setTags(db, taskID: tagged.id, tagIDs: [id, keeper])
            try TodoRepository.setTags(db, taskID: also.id, tagIDs: [id])
        }
        XCTAssertEqual(try tagIDs(of: tagged.id).count, 2)

        model.deleteTag(id: id)

        XCTAssertEqual(try tagIDs(of: tagged.id), [keeper], "only the deleted one goes")
        XCTAssertTrue(try tagIDs(of: also.id).isEmpty)
        XCTAssertEqual(try tags().map(\.id), [keeper])
    }

    func testDeletingATagKeepsTheTasks() throws {
        let todo = try database.writer.write { db in
            try TodoRepository.insert(db, Todo(title: "survivor"))
        }
        let id = try XCTUnwrap(model.createTag(name: "doomed"))
        try database.writer.write { db in
            try TodoRepository.setTags(db, taskID: todo.id, tagIDs: [id])
        }

        model.deleteTag(id: id)

        let still = try database.writer.read { db in try Todo.fetchOne(db, key: todo.id) }
        XCTAssertNotNil(still, "a tag is a label, not an owner")
    }

    func testDeletingTheTagYouAreLookingAtSendsYouSomewhereReal() throws {
        let id = try XCTUnwrap(model.createTag(name: "doomed"))
        model.query.selection = .tag(id)

        model.deleteTag(id: id)

        XCTAssertEqual(model.query.selection, .smart(.today))
    }
}
