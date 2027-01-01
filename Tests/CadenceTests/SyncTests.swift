import XCTest
import GRDB
@testable import Cadence

/// Two copies of the tasks, and a server between them.
///
/// Everything here goes through the exchange itself — composed, encoded,
/// decoded, answered, settled — because what is being tested is that three
/// databases end up saying the same thing, and not that any one function does.
final class SyncTests: XCTestCase {

    private var server: AppDatabase!
    private var mac: AppDatabase!
    private var other: AppDatabase!

    override func setUpWithError() throws {
        server = try .inMemory()
        mac = try .inMemory()
        other = try .inMemory()
    }

    // MARK: - Doing it

    @discardableResult
    private func round(_ copy: AppDatabase, loseAnswer: Bool = false) throws -> Bool {
        let (request, upTo) = try SyncExchange.compose(in: copy.writer, person: nil)
        let sent = try JSONDecoder().decode(SyncExchange.Request.self, from: JSONEncoder().encode(request))
        let answer = try SyncExchange.answer(sent, in: server.writer)
        if loseAnswer { return false }
        let heard = try JSONDecoder().decode(SyncExchange.Response.self, from: JSONEncoder().encode(answer))
        return try SyncExchange.settle(heard, upTo: upTo, in: copy.writer)
    }

    private func sync(_ copy: AppDatabase, file: StaticString = #filePath, line: UInt = #line) throws {
        for _ in 0..<6 where try round(copy) { return }
        XCTFail("still had something to say after six rounds", file: file, line: line)
    }

    /// Everybody up to date with everybody.
    private func syncAll() throws {
        for copy in [mac!, other!, mac!, other!] { try sync(copy) }
    }

    /// Every synced row of a copy, in an order that does not depend on it.
    private func contents(_ copy: AppDatabase) throws -> [String] {
        try copy.writer.read { db in
            try SyncLog.tables.flatMap { table in
                try Row.fetchAll(db, sql: "SELECT \(table.columns.joined(separator: ", ")) FROM \(table.name)")
                    .map { row in table.name + "|" + table.columns.map { "\(row[$0] as DatabaseValue)" }.joined(separator: "|") }
                    .sorted()
            }
        }
    }

    private func assertAgree(file: StaticString = #filePath, line: UInt = #line) throws {
        let expected = try contents(server)
        for (name, copy) in [("the Mac", mac!), ("the other Mac", other!)] {
            let found = try contents(copy)
            // Only the rows that differ: the rest is a wall of text.
            XCTAssertEqual(found.filter { !expected.contains($0) }, [], "only on \(name)", file: file, line: line)
            XCTAssertEqual(expected.filter { !found.contains($0) }, [], "only on the server, not \(name)", file: file, line: line)
        }
        for copy in [server!, mac!, other!] {
            XCTAssertEqual(try copy.writer.read { try Row.fetchAll($0, sql: "PRAGMA foreign_key_check").count }, 0)
        }
    }

    @discardableResult
    private func add(_ title: String, to copy: AppDatabase, parent: String? = nil, tags: [String] = []) throws -> String {
        let todo = Todo(title: title, status: .todo, parentID: parent)
        try copy.writer.write { db in
            let ids = try tags.map { try CatalogRepository.findOrCreateTag(db, named: $0).id }
            try TodoRepository.insert(db, todo, tagIDs: ids)
        }
        return todo.id
    }

    private func edit(_ id: String, on copy: AppDatabase, _ change: @escaping (inout Todo) -> Void) throws {
        try copy.writer.write { db in
            var todo = try XCTUnwrap(try TodoRepository.fetch(db, id: id))
            change(&todo)
            try TodoRepository.update(db, todo)
        }
    }

    private func todo(_ id: String, on copy: AppDatabase) throws -> Todo? {
        try copy.writer.read { try TodoRepository.fetch($0, id: id) }
    }

    /// Clocks are read to the millisecond, and "later" has to mean it.
    private func later() { Thread.sleep(forTimeInterval: 0.004) }

    private func block(_ task: String, on copy: AppDatabase, hour: Int, minutes: Int = 60) throws {
        let start = Calendar.current.date(bySettingHour: hour, minute: 0, second: 0, of: Date())!
        try copy.writer.write { db in
            try TodoRepository.insertBlock(db, TimeBlock(
                taskID: task, startAt: start, endAt: start.addingTimeInterval(Double(minutes) * 60)
            ))
        }
    }

    // MARK: - The ordinary day

    func testWhatIsMadeOnOneCopyReachesTheOther() throws {
        let project = Project(name: "Home", colorHex: "#34C759")
        try mac.writer.write { try CatalogRepository.insert($0, project) }
        let parent = try add("Fix the gate", to: mac, tags: ["outdoors", "house"])
        try add("Buy hinges", to: mac, parent: parent)
        try edit(parent, on: mac) { $0.projectID = project.id; $0.notes = "Two of them, “heavy”.\n修门" }
        try block(parent, on: mac, hour: 14)
        try mac.writer.write { try ProgressRepository.addNote($0, taskID: parent, text: "measured", at: Date()) }

        try syncAll()
        try assertAgree()
        XCTAssertEqual(try contents(other).count, 9, "a project, two tags, two tasks, two links, a block and a note")
    }

    func testAChangeAndADeletionTravel() throws {
        let kept = try add("Keep", to: mac), gone = try add("Go", to: mac, tags: ["x"])
        try syncAll()
        try edit(kept, on: other) { $0.title = "Kept" }
        try other.writer.write { try TodoRepository.delete($0, id: gone) }
        try syncAll()
        try assertAgree()
        XCTAssertEqual(try todo(kept, on: mac)?.title, "Kept")
        XCTAssertNil(try todo(gone, on: mac))
    }

    func testWorkDoneOfflineArrivesOnBothSides() throws {
        try syncAll()
        let here = try add("On the train", to: mac), there = try add("On the iPad", to: server)
        try syncAll()
        try assertAgree()
        XCTAssertNotNil(try todo(here, on: other))
        XCTAssertNotNil(try todo(there, on: mac))
    }

    func testTheLaterOfTwoEditsStands() throws {
        let id = try add("Draft", to: mac)
        try syncAll()
        try edit(id, on: mac) { $0.title = "Earlier" }
        later()
        try edit(id, on: other) { $0.title = "Later" }
        // The later edit is sent first, so the earlier one is turned down —
        // and whoever sent it has to be told why.
        try sync(other); try sync(mac); try sync(other)
        try assertAgree()
        XCTAssertEqual(try todo(id, on: mac)?.title, "Later")
    }

    /// A Mac whose clock is an hour slow still gets to change what it can see.
    func testAnEditMadeAfterSeeingAnotherBeatsItWhateverTheClocksSay() throws {
        let id = try add("Draft", to: other)
        try other.writer.write {
            try $0.execute(sql: "UPDATE sync_row SET changedAt = changedAt + 3600000")
        }
        try syncAll()
        try edit(id, on: mac) { $0.title = "Seen, then changed" }
        try syncAll()
        try assertAgree()
        XCTAssertEqual(try todo(id, on: other)?.title, "Seen, then changed")
    }

    func testAnAnswerThatNeverArrivesCostsNothing() throws {
        try syncAll()
        let id = try add("Once", to: mac)
        try round(mac, loseAnswer: true)
        try round(mac, loseAnswer: true)
        try syncAll()
        try assertAgree()
        XCTAssertNotNil(try todo(id, on: other))
        XCTAssertEqual(try contents(server).count, 1)
    }

    func testNothingToSayIsNothingSent() throws {
        try add("Settled", to: mac, tags: ["a"])
        try syncAll()
        let before = try server.writer.read(SyncLog.seq)
        try syncAll()
        XCTAssertEqual(try server.writer.read(SyncLog.seq), before, "the copies keep telling each other the same thing")
        XCTAssertEqual(try mac.writer.read(SyncExchange.waiting), 0)
    }

    func testWritingTheSameValuesAgainIsNotAChange() throws {
        let id = try add("Same", to: mac)
        try syncAll()
        try mac.writer.write { db in
            let todo = try XCTUnwrap(try Todo.fetchOne(db, key: id))
            try todo.update(db)
        }
        XCTAssertEqual(try mac.writer.read(SyncExchange.waiting), 0)
    }

    func testThisMacsCalendarEventsStayOnThisMac() throws {
        let id = try add("Meeting", to: mac)
        try block(id, on: mac, hour: 9)
        try syncAll()
        try mac.writer.write { try $0.execute(sql: "UPDATE time_block SET externalEventID = 'mine'") }
        XCTAssertEqual(try mac.writer.read(SyncExchange.waiting), 0, "a calendar's own bookkeeping was sent")
        try block(id, on: other, hour: 9, minutes: 30)
        try syncAll()
        XCTAssertNil(try other.writer.read { try String.fetchOne($0, sql: "SELECT externalEventID FROM time_block") })
    }

    // MARK: - Two copies, each right, together wrong

    func testATaskScheduledTwiceHasOneBlockAndItsDate() throws {
        let id = try add("Once only", to: mac)
        try syncAll()
        try block(id, on: mac, hour: 9, minutes: 30)
        later()
        try block(id, on: other, hour: 15, minutes: 90)
        try syncAll()
        try assertAgree()
        let blocks = try mac.writer.read { try TimeBlock.fetchAll($0) }
        XCTAssertEqual(blocks.count, 1)
        let task = try XCTUnwrap(try todo(id, on: mac))
        XCTAssertEqual(task.dueAt, blocks[0].startAt)
        XCTAssertEqual(task.estimateMinutes, 90)
    }

    func testTheSameTagMadeTwiceIsOneTag() throws {
        let one = try add("One", to: mac, tags: ["Work"]), two = try add("Two", to: other, tags: ["work"])
        try syncAll()
        try assertAgree()
        for copy in [mac!, other!] {
            let tags = try copy.writer.read { try Tag.fetchAll($0) }
            XCTAssertEqual(tags.count, 1)
            XCTAssertEqual(tags.first?.name.lowercased(), "work")
            let on = try copy.writer.read { try String.fetchSet($0, sql: "SELECT taskID FROM task_tag") }
            XCTAssertEqual(on, [one, two])
        }
    }

    /// The losing tag goes on being used by a copy that has not heard yet.
    func testATagUsedAfterItWasMergedStillLands() throws {
        let one = try add("One", to: mac, tags: ["work"])
        let two = try add("Two", to: other, tags: ["work"])
        try sync(mac); try sync(other)
        let three = try add("Three", to: mac, tags: ["work"])
        try syncAll()
        try assertAgree()
        let on = try other.writer.read { try String.fetchSet($0, sql: "SELECT taskID FROM task_tag") }
        XCTAssertEqual(on, [one, two, three])
    }

    func testASubtaskOfADeletedTaskIsKept() throws {
        let parent = try add("Parent", to: mac)
        try syncAll()
        try mac.writer.write { try TodoRepository.delete($0, id: parent) }
        let child = try add("Typed by somebody", to: other, parent: parent)
        try syncAll()
        try assertAgree()
        let found = try XCTUnwrap(try todo(child, on: mac), "what somebody typed was thrown away")
        XCTAssertNil(found.parentID)
    }

    func testABlockForADeletedTaskGoesWithIt() throws {
        let id = try add("Gone", to: mac)
        try syncAll()
        try mac.writer.write { try TodoRepository.delete($0, id: id) }
        later()
        try other.writer.write { db in
            try TimeBlock(taskID: id, startAt: Date(), endAt: Date().addingTimeInterval(600)).insert(db)
        }
        try syncAll()
        try assertAgree()
    }

    func testDeletingAProjectLeavesItsTasks() throws {
        let project = Project(name: "Old", colorHex: "#34C759")
        try mac.writer.write { try CatalogRepository.insert($0, project) }
        let id = try add("Stays", to: mac)
        try edit(id, on: mac) { $0.projectID = project.id }
        try syncAll()
        try mac.writer.write { try CatalogRepository.deleteProject($0, id: project.id) }
        try syncAll()
        try assertAgree()
        XCTAssertNotNil(try todo(id, on: other))
        XCTAssertNil(try todo(id, on: other)?.projectID)
    }

    func testDeletingATaskTakesItsSubtasksEverywhere() throws {
        let parent = try add("Parent", to: mac, tags: ["t"])
        try add("Child", to: mac, parent: parent)
        try block(parent, on: mac, hour: 10)
        try syncAll()
        try other.writer.write { try TodoRepository.delete($0, id: parent) }
        try syncAll()
        try assertAgree()
        XCTAssertEqual(try mac.writer.read { try Todo.fetchCount($0) }, 0)
    }

    // MARK: - Coming and going

    func testAMacWithTasksJoiningAServerWithTasksKeepsBoth() throws {
        try add("From the server", to: server, tags: ["shared"])
        try add("From the Mac", to: mac, tags: ["shared"])
        try syncAll()
        try assertAgree()
        XCTAssertEqual(try mac.writer.read { try Todo.fetchCount($0) }, 2)
        XCTAssertEqual(try mac.writer.read { try Tag.fetchCount($0) }, 1)
    }

    func testTasksFromBeforeThereWasALogAreSentToo() throws {
        // As they are after the migration: older than any change, not unsent.
        let id = try add("Years old", to: mac)
        try mac.writer.write { try $0.execute(sql: "UPDATE sync_row SET seq = 1, changedAt = 0") }
        try syncAll()
        XCTAssertNotNil(try todo(id, on: other))
        try edit(id, on: other) { $0.title = "Newer" }
        try syncAll()
        XCTAssertEqual(try todo(id, on: mac)?.title, "Newer")
        try assertAgree()
    }

    func testMovingToAnotherServerTakesEverythingAlong() throws {
        let id = try add("Comes too", to: mac)
        try syncAll()
        server = try .inMemory()
        try syncAll()
        try assertAgree()
        XCTAssertNotNil(try todo(id, on: server))
    }

    func testAServerPutBackFromABackupIsCaughtUp() throws {
        try add("Before", to: mac)
        try syncAll()
        let backup = try DatabaseQueue()
        try server.writer.backup(to: backup)
        let after = try add("After the backup", to: mac)
        try syncAll()
        server = try AppDatabase(backup)
        try syncAll()
        try assertAgree()
        XCTAssertNotNil(try todo(after, on: server), "the server lost a task its Macs still had")
    }

    func testLeavingAndComingBackDoesNotDouble() throws {
        try add("One", to: mac, tags: ["t"])
        try syncAll()
        try mac.writer.write(SyncExchange.leave)
        let alone = try add("While away", to: mac)
        try syncAll()
        try assertAgree()
        XCTAssertNotNil(try todo(alone, on: other))
        XCTAssertEqual(try server.writer.read { try Todo.fetchCount($0) }, 2)
    }

    // MARK: - A long afternoon

    /// Three copies, a few hundred things done at random, some of them while
    /// out of touch. Whatever happened, they must agree at the end and every
    /// rule the app keeps must hold.
    func testCopiesAgreeWhateverHappened() throws {
        // More of them, when something in here has been changed.
        let afternoons = ProcessInfo.processInfo.environment["CADENCE_SYNC_SEEDS"].flatMap(Int.init) ?? 12
        for seed in 0..<afternoons {
            try setUpWithError()
            var random = Seeded(state: UInt64(seed) &* 7919 &+ 17)
            let copies = [mac!, other!, server!]
            for _ in 0..<120 {
                let copy = copies.randomElement(using: &random)!
                let ids = try copy.writer.read { try String.fetchAll($0, sql: "SELECT id FROM task ORDER BY id") }
                let id = ids.randomElement(using: &random)
                switch Int.random(in: 0..<13, using: &random) {
                case 0, 1: try add("Task \(Int.random(in: 0..<999, using: &random))", to: copy, tags: ["a", "B", "c"].filter { _ in Bool.random(using: &random) })
                case 2: if let id { try add("Under", to: copy, parent: id) }
                case 3: if let id { try edit(id, on: copy) { $0.title = "Renamed \($0.title.count)" } }
                case 4: if let id { try copy.writer.write { try TodoRepository.delete($0, id: id) } }
                case 5, 6: if let id { try block(id, on: copy, hour: Int.random(in: 8..<18, using: &random), minutes: 30) }
                case 7: if let id { try copy.writer.write { try TodoRepository.complete($0, id: id) } }
                case 8: if let id { _ = try copy.writer.write { try ProgressRepository.startSession($0, taskID: id, stoppingOthers: false) } }
                case 10: if let id { try copy.writer.write { db in
                    try TodoRepository.setRepeat(db, id: id, rule: [RepeatRule(unit: .day), RepeatRule(unit: .month, day: 31), nil].randomElement(using: &random)!)
                } }
                case 11: if let id { try copy.writer.write { try TodoRepository.setStatus($0, id: id, status: .todo) } }
                case 9: try copy.writer.write { db in
                    if let tag = try Tag.fetchOne(db) { try CatalogRepository.deleteTag(db, id: tag.id) }
                }
                default: if copy !== server { try sync(copy) }
                }
            }
            try syncAll()
            try assertAgree()
            let rules = try server.writer.read { db in
                (try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM (SELECT taskID FROM time_block GROUP BY taskID HAVING COUNT(*) > 1)")!,
                 try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM time_block b JOIN task t ON t.id = b.taskID WHERE t.dueAt IS NOT b.startAt")!,
                 try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM (SELECT taskID FROM progress_entry WHERE kind = 'session' AND endedAt IS NULL GROUP BY taskID HAVING COUNT(*) > 1)")!,
                 try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM tag WHERE instr(name, char(1)) > 0")!)
            }
            XCTAssertEqual(rules.0, 0, "a task with two blocks (seed \(seed))")
            XCTAssertEqual(rules.1, 0, "a task whose date is not its block's (seed \(seed))")
            XCTAssertEqual(rules.2, 0, "two clocks on one task (seed \(seed))")
            XCTAssertEqual(rules.3, 0, "a tag left under its holding name (seed \(seed))")
        }
    }

    /// Both out of touch, both finish the same task: one next one and not two.
    func testARepeatingTaskFinishedOnTwoCopiesHasOneNext() throws {
        let id = try add("Check the statement", to: mac, tags: ["money"])
        try add("Card one", to: mac, parent: id)
        try mac.writer.write { try TodoRepository.setRepeat($0, id: id, rule: RepeatRule(unit: .month, day: 1)) }
        try block(id, on: mac, hour: 9, minutes: 30)
        try syncAll()
        for copy in [mac!, other!] { try copy.writer.write { try TodoRepository.complete($0, id: id) } }
        try syncAll()
        try assertAgree()
        let (open, blocks) = try server.writer.read { db in
            (try Todo.fetchAll(db, sql: "SELECT * FROM task WHERE status = 'todo' ORDER BY parentID IS NOT NULL"),
             try TimeBlock.fetchAll(db, sql: "SELECT * FROM time_block WHERE taskID <> ?", arguments: [id]))
        }
        XCTAssertEqual(open.map(\.title), ["Check the statement", "Card one"])
        XCTAssertEqual(open[1].parentID, open[0].id)
        XCTAssertEqual(blocks.map(\.taskID), [open[0].id])
    }

    /// A Mac that was updated after its server had been given a rule.
    func testARuleHeardBeforeThereWasAnywhereToPutItIsNotLost() throws {
        let id = try add("Water the plants", to: mac)
        try syncAll()
        try server.writer.write { try TodoRepository.setRepeat($0, id: id, rule: RepeatRule(unit: .week, weekdays: [2])) }
        try syncAll()
        // As the older version would have left it, and as the update leaves it.
        try mac.writer.write { db in
            try db.execute(sql: "UPDATE sync_state SET applying = 1")
            try db.execute(sql: "UPDATE task SET repeatRule = NULL, repeatDay = NULL")
            try db.execute(sql: "UPDATE sync_state SET applying = 0, pulled = 0")
        }
        try syncAll()
        try assertAgree()
        XCTAssertNotNil(try mac.writer.read { try TodoRepository.fetch($0, id: id)?.repeats })
    }

    private struct Seeded: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E3779B97F4A7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
            z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
            return z ^ (z >> 31)
        }
    }
}
