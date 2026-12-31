import XCTest
import GRDB
@testable import Cadence

/// Opening, following and putting away the detail panel.
///
/// The reported friction was two-sided: a click selected a task and a *second*
/// click was needed to open detail, and once open the panel stayed until it
/// was closed by hand. Both are about the panel not tracking what you are
/// doing, so both are fixed here rather than by making one click open a
/// window — which is also how you select a row to drag, complete or arrow
/// through.
@MainActor
final class InspectorFlowTests: XCTestCase {

    private var database: AppDatabase!
    private var model: AppModel!

    override func setUp() async throws {
        database = try AppDatabase.inMemory()
        model = AppModel(database: database)
    }

    override func tearDown() async throws {
        model = nil
        database = nil
    }

    @discardableResult
    private func insert(_ title: String) throws -> Todo {
        try database.writer.write { db in try TodoRepository.insert(db, Todo(title: title)) }
    }

    // MARK: - Following

    func testSelectingAnotherTaskMovesAnOpenPanelToIt() async throws {
        let first = try insert("first")
        let second = try insert("second")

        model.inspect(first.id)
        model.selection = [second.id]

        XCTAssertEqual(model.inspectedID, second.id)
    }

    func testSelectingDoesNotOpenAPanelThatWasClosed() async throws {
        let todo = try insert("a task")
        model.selection = [todo.id]
        XCTAssertNil(model.inspectedID, "selection alone must not throw a window at you")
    }

    func testAMultipleSelectionLeavesThePanelOnTheTaskItHad() async throws {
        let first = try insert("first")
        let second = try insert("second")

        model.inspect(first.id)
        model.selection = [first.id, second.id]

        XCTAssertEqual(model.inspectedID, first.id, "there is no one task to show")
    }

    // MARK: - Putting it away

    func testClearingTheSelectionClosesThePanel() async throws {
        let todo = try insert("a task")
        model.inspect(todo.id)
        model.selection = [todo.id]

        model.selection = []

        XCTAssertNil(model.inspectedID)
    }

    func testClearingTheSelectionLeavesAPanelOpenedFromElsewhereAlone() async throws {
        // Opened from a calendar block or the menu bar, where the list
        // selection was never involved: nothing changed, so nothing closes.
        let todo = try insert("a task")
        model.inspect(todo.id)
        model.selection = []
        XCTAssertEqual(model.inspectedID, todo.id)
    }

    // MARK: - Where it sits

    func testFollowingYourSelectionDoesNotCountAsAskingForIt() async throws {
        // The panel repositions per request, so a follow must not bump the
        // counter — otherwise it slides to the pointer on every click and the
        // thing you are reading moves while you read it.
        let first = try insert("first")
        let second = try insert("second")

        model.inspect(first.id)
        let afterRequest = model.inspectRequests
        model.selection = [second.id]

        XCTAssertEqual(model.inspectRequests, afterRequest)
    }

    func testAskingForATaskCountsEveryTime() async throws {
        let todo = try insert("a task")
        model.inspect(todo.id)
        let once = model.inspectRequests
        model.inspect(todo.id)
        XCTAssertEqual(model.inspectRequests, once + 1, "re-asking re-places it")
    }
}
