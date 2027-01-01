import XCTest
import GRDB
@testable import Cadence

final class RepeatRuleTests: XCTestCase {

    private let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        return calendar
    }()

    private func day(_ stamp: String) -> Date { RepeatRule.day(stamp, calendar: calendar)! }

    /// The day after the one on `from`, as of `today`.
    private func next(_ phrase: String, from: String, on today: String? = nil) throws -> String {
        let rule = try XCTUnwrap(RepeatRule(phrase: phrase), phrase)
        let after = calendar.date(byAdding: .day, value: 1, to: day(from))!
        let next = rule.next(from: day(from), notBefore: max(after, day(today ?? from)), calendar: calendar)
        return RepeatRule.stamp(next, calendar: calendar)
    }

    func testTheNextOne() throws {
        // 2027-02-01 is a Monday.
        for (phrase, from, today, expected) in [
            ("every day", "2027-02-01", nil, "2027-02-02"),
            ("every 3 days", "2027-02-01", "2027-02-05", "2027-02-07"),
            ("every 3 days", "2027-02-01", "2027-02-07", "2027-02-07"),
            ("every weekday", "2027-02-05", nil, "2027-02-08"),
            ("every mon and thu", "2027-02-01", nil, "2027-02-04"),
            ("every mon and thu", "2027-02-04", nil, "2027-02-08"),
            ("every 2 weeks on monday", "2027-02-01", nil, "2027-02-15"),
            ("every 2 weeks on mon, sun", "2027-02-01", nil, "2027-02-07"),
            ("every 2 weeks on monday", "2027-02-01", "2027-02-16", "2027-03-01"),
            ("every month on the 1st", "2027-02-01", "2027-02-05", "2027-03-01"),
            ("every month on the 1st", "2027-02-01", "2027-06-20", "2027-07-01"),
            ("every month on the 31st", "2027-01-31", nil, "2027-02-28"),
            ("every month on the 31st", "2027-02-28", nil, "2027-03-31"),
            ("every month on the 30th", "2028-01-30", nil, "2028-02-29"),
            ("every 3 months on the 15th", "2027-11-15", nil, "2028-02-15"),
            ("every year on feb 29", "2027-02-28", nil, "2028-02-29"),
            ("every 2 years on 7/4", "2027-07-04", nil, "2029-07-04"),
            // Over both changes of the clocks.
            ("every day", "2027-03-13", nil, "2027-03-14"),
            ("every day", "2027-11-06", "2027-11-08", "2027-11-08")
        ] as [(String, String, String?, String)] {
            XCTAssertEqual(try next(phrase, from: from, on: today), expected, "\(phrase) from \(from) on \(today ?? "the day")")
        }
    }

    func testWhatIsSaidAndKeptCanBeReadBack() throws {
        for phrase in [
            "every day", "every 3 days", "every weekday", "every weekend", "every Monday", "every Mon, Wed and Fri",
            "every 2 weeks on Monday", "every 2 weeks on Sat and Sun", "every 2 weeks on weekdays", "every month on the 1st",
            "every month on the 22nd", "every month on the 13th", "every month on the last day", "every 6 months on the 15th",
            "every year on Feb 29", "every 2 years on Dec 1", "every 2 weeks on Mon and Thu until Dec 31, 2027",
            "every month on the last day until May 1, 2028"
        ] {
            let rule = try XCTUnwrap(RepeatRule(phrase: phrase), phrase)
            XCTAssertEqual(rule.phrase, phrase)
            XCTAssertEqual(RepeatRule(storage: rule.storage), rule, rule.storage)
        }
    }

    func testOtherWaysOfSayingIt() {
        for (text, phrase) in [
            ("daily", "every day"), ("Weekly on Tue", "every Tuesday"), ("monthly on the 5th", "every month on the 5th"),
            ("every other day", "every 2 days"), ("every other friday", "every 2 weeks on Friday"),
            ("every 2nd week on mon", "every 2 weeks on Monday"), ("every 1st", "every month on the 1st"),
            ("every 15th of the month", "every month on the 15th"), ("every month the last day", "every month on the last day"),
            ("2 weeks on mon & wed", "every 2 weeks on Mon and Wed"), ("every mondays", "every Monday"),
            ("every year on 4 July", "every year on Jul 4"), ("EVERY MONTH ON 3", "every month on the 3rd"),
            ("every sun", "every Sunday")
        ] {
            XCTAssertEqual(RepeatRule(phrase: text)?.phrase, phrase, text)
        }
        for text in ["", "every", "every 0 days", "sometimes", "every month on the 32nd", "every year on feb 30", "every 2nd monday", "every mon blah"] {
            XCTAssertNil(RepeatRule(phrase: text), text)
        }
    }

    func testARuleFromALaterVersionIsLeftAlone() {
        for storage in ["", "FREQ=HOURLY", "FREQ=MONTHLY;BYDAY=2MO", "FREQ=DAILY;COUNT=3", "FREQ=DAILY;INTERVAL=0"] {
            XCTAssertNil(RepeatRule(storage: storage), storage)
        }
    }

    // MARK: - Typed

    /// 2027-01-29 is a Friday.
    private func parse(_ text: String, hour: Int = 10) -> ParsedCapture {
        CaptureParser.parse(text, now: day("2027-01-29").addingTimeInterval(Double(hour) * 3600), calendar: calendar)
    }

    func testTypedWithATask() {
        let bill = parse("Check the card every month on the 1st #money")
        XCTAssertEqual(bill.title, "Check the card")
        XCTAssertEqual(bill.repeats?.phrase, "every month on the 1st")
        XCTAssertEqual(bill.dueAt, day("2027-02-01"))
        XCTAssertTrue(bill.summaryChips.contains("every month on the 1st"))

        let standup = parse("Standup every weekday 9:30am")
        XCTAssertEqual(standup.title, "Standup")
        XCTAssertEqual(standup.scheduledAt, day("2027-02-01").addingTimeInterval(9.5 * 3600), "today's has gone by")
        XCTAssertEqual(parse("Standup every weekday 9:30am", hour: 8).scheduledAt, day("2027-01-29").addingTimeInterval(9.5 * 3600))

        XCTAssertTrue(parse("Call Dana 3pm").timeOnly)
        XCTAssertFalse(parse("Call Dana tomorrow 3pm").timeOnly)
        XCTAssertFalse(parse("Call Dana tomorrow").timeOnly)

        let dated = parse("Rent every month 2/5")
        XCTAssertEqual(dated.dueAt, day("2027-02-05"))
        XCTAssertFalse(dated.dateIsImplied)

        XCTAssertEqual(parse("Plants every month on 3pm").repeats?.phrase, "every month", "3pm is a time")
    }

    func testUntil() {
        for (text, until) in [
            ("every day until 12/31", "2027-12-31"), ("every day until 1/5", "2028-01-05"), ("every day until 6/1/28", "2028-06-01"),
            ("every day until Dec 31, 2028", "2028-12-31"), ("every day until 3 march", "2027-03-03"),
            ("every day until the 3rd of march", "2027-03-03"), ("every day until June", "2027-06-30"),
            ("every day until feb 2028", "2028-02-29"), ("every day until 2027-4-9", "2027-04-09"), ("every day until mon", "2027-02-01")
        ] {
            XCTAssertEqual(RepeatRule(phrase: text, now: day("2027-01-29"), calendar: calendar)?.until, until, text)
        }
        XCTAssertNil(RepeatRule(phrase: "every day until later"))
        XCTAssertNil(RepeatRule(phrase: "every day until marketing"))
        XCTAssertNil(RepeatRule(phrase: "every day until 2/30/2028"))

        let typed = parse("Stretch every weekday 9:30am until Dec 31 #health")
        XCTAssertEqual(typed.title, "Stretch")
        XCTAssertEqual(typed.repeats?.phrase, "every weekday until Dec 31, 2027")
        XCTAssertEqual(typed.scheduledAt, day("2027-02-01").addingTimeInterval(9.5 * 3600))
        XCTAssertEqual(parse("Wait until Dec 31").title, "Wait until Dec 31", "only after an every")
    }

    func testATitleThatOnlySoundsLikeOne() {
        for title in ["Write the daily report", "Reply to everyone", "Read every page", "Every Sundance film"] {
            XCTAssertNil(parse(title).repeats, title)
            XCTAssertEqual(parse(title).title, title)
        }
    }
}

/// What finishing one does.
final class RepeatSeriesTests: XCTestCase {

    private var database: AppDatabase!
    private let calendar = Calendar.current

    override func setUpWithError() throws { database = try .inMemory() }

    private func day(_ stamp: String, hour: Int = 0) -> Date {
        calendar.date(byAdding: .hour, value: hour, to: RepeatRule.day(stamp, calendar: calendar)!)!
    }

    private func add(_ phrase: String, on stamp: String, tags: [String] = []) throws -> String {
        var todo = Todo(title: "Check the card", notes: "Both of them", priority: .high, estimateMinutes: 20, dueAt: day(stamp))
        todo.setRepeat(RepeatRule(phrase: phrase)!, on: day(stamp), calendar: calendar)
        try database.writer.write { [todo] db in
            let tags = try tags.map { try CatalogRepository.findOrCreateTag(db, named: $0).id }
            try TodoRepository.insert(db, todo, tagIDs: tags)
        }
        return todo.id
    }

    private func write<T>(_ work: (Database) throws -> T) throws -> T { try database.writer.write(work) }
    private func finish(_ id: String, on stamp: String) throws {
        try write { try TodoRepository.complete($0, id: id, now: day(stamp, hour: 12)) }
    }
    private func open() throws -> [TodoDetail] {
        try write { db in
            try Todo.fetchAll(db, sql: "SELECT * FROM task WHERE status = 'todo' AND parentID IS NULL")
                .compactMap { try TodoRepository.fetchDetail(db, id: $0.id) }
        }
    }
    private func onlyDay() throws -> String {
        let open = try open()
        XCTAssertEqual(open.count, 1)
        return RepeatRule.stamp(try XCTUnwrap(open.first?.todo.dueAt), calendar: calendar)
    }

    func testTheNextOneIsTheSameTaskOnItsOwnDay() throws {
        let id = try add("every month on the 1st", on: "2027-02-01", tags: ["money"])
        try write { db in
            var step = Todo(title: "Card one", parentID: id, dueAt: day("2027-02-02"))
            try TodoRepository.insert(db, step)
            try TodoRepository.complete(db, id: step.id, now: day("2027-02-01"))
            step = Todo(title: "Card two", parentID: id)
            try TodoRepository.insert(db, step)
            try TodoRepository.insertBlock(db, TimeBlock(taskID: id, startAt: day("2027-02-01", hour: 14), endAt: day("2027-02-01", hour: 15)))
            _ = try ProgressRepository.addNote(db, taskID: id, text: "Half done", at: day("2027-02-01"))
        }
        try finish(id, on: "2027-02-05")

        let next = try XCTUnwrap(try open().first)
        XCTAssertEqual(next.todo.title, "Check the card")
        XCTAssertEqual(next.todo.notes, "Both of them")
        XCTAssertEqual(next.todo.priority, .high)
        XCTAssertEqual(next.todo.estimateMinutes, 60)
        XCTAssertEqual(next.todo.dueAt, day("2027-03-01", hour: 14))
        XCTAssertEqual(next.blocks.map(\.startAt), [day("2027-03-01", hour: 14)])
        XCTAssertEqual(next.blocks.map(\.durationMinutes), [60])
        XCTAssertEqual(next.tags.map(\.name), ["money"])
        XCTAssertEqual(next.children.map(\.todo.title), ["Card one", "Card two"])
        XCTAssertEqual(next.children.map(\.todo.status), [.todo, .todo])
        XCTAssertEqual(next.children.first?.todo.dueAt, day("2027-03-02"))
        XCTAssertTrue(next.progressEntries.isEmpty, "what was recorded stays where it was recorded")
        XCTAssertEqual(next.todo.repeats?.phrase, "every month on the 1st")

        try finish(next.id, on: "2027-03-01")
        XCTAssertEqual(try onlyDay(), "2027-04-01")
    }

    func testMovingOneDoesNotMoveTheRest() throws {
        for (moved, done) in [("2027-02-05", "2027-02-05"), ("2027-01-28", "2027-01-28")] {
            try setUpWithError()
            let id = try add("every month on the 1st", on: "2027-02-01")
            try write { try TodoRepository.moveToDay($0, id: id, day: day(moved)) }
            try finish(id, on: done)
            XCTAssertEqual(try onlyDay(), "2027-03-01", "moved to \(moved)")
        }
    }

    func testMissedOnesArePassedOver() throws {
        try finish(try add("every day", on: "2027-02-01"), on: "2027-02-09")
        XCTAssertEqual(try onlyDay(), "2027-02-09", "today's is still to do")
    }

    func testWithNoDateItStillHasANext() throws {
        let id = try add("every month on the 1st", on: "2027-02-01")
        try write { try $0.execute(sql: "UPDATE task SET dueAt = NULL WHERE id = ?", arguments: [id]) }
        try finish(id, on: "2027-02-03")
        XCTAssertEqual(try onlyDay(), "2027-03-01")
    }

    func testCancellingSkipsOneAndStoppingEndsIt() throws {
        let id = try add("every monday", on: "2027-02-01")
        try write { try TodoRepository.setStatus($0, id: id, status: .cancelled, now: day("2027-02-01")) }
        XCTAssertEqual(try onlyDay(), "2027-02-08")
        let next = try XCTUnwrap(try open().first?.id)
        try write { try TodoRepository.setRepeat($0, id: next, rule: nil) }
        try finish(next, on: "2027-02-08")
        XCTAssertTrue(try open().isEmpty)
    }

    func testItStopsAfterTheLastDay() throws {
        let id = try add("every monday until 2/8/2027", on: "2027-02-01")
        try finish(id, on: "2027-02-01")
        XCTAssertEqual(try onlyDay(), "2027-02-08", "the last day counts")
        let last = try XCTUnwrap(try open().first?.id)
        try finish(last, on: "2027-02-08")
        XCTAssertTrue(try open().isEmpty)
        try write { try TodoRepository.setStatus($0, id: last, status: .todo) }
        XCTAssertEqual(try open().map(\.id), [last])
    }

    func testPutBackTakesTheNextOneWithIt() throws {
        let id = try add("every monday", on: "2027-02-01")
        try finish(id, on: "2027-02-01")
        try write { try TodoRepository.setStatus($0, id: id, status: .todo) }
        XCTAssertEqual(try open().map(\.id), [id])

        // Unless something has been done with it. And never a second one.
        try finish(id, on: "2027-02-01")
        let next = try XCTUnwrap(try open().first?.todo)
        try write { db in
            var next = next
            next.notes = "Ask about the fee"
            try TodoRepository.update(db, next)
            try TodoRepository.setStatus(db, id: id, status: .todo)
        }
        XCTAssertEqual(try open().count, 2)
        try finish(id, on: "2027-02-01")
        XCTAssertEqual(try open().map(\.todo.notes), ["Ask about the fee"])
    }

    func testSettingARuleMovesADateItNeverFallsOn() throws {
        func set(_ phrase: String, on stamp: String?, keeping: Bool = false) throws -> String {
            let todo = Todo(title: "x", dueAt: stamp.map { day($0) })
            return try write { db in
                try TodoRepository.insert(db, todo)
                try TodoRepository.setRepeat(db, id: todo.id, rule: RepeatRule(phrase: phrase), keepingDate: keeping, now: day("2027-02-03", hour: 9))
                return RepeatRule.stamp(try TodoRepository.fetch(db, id: todo.id)!.dueAt!, calendar: calendar)
            }
        }
        XCTAssertEqual(try set("every month on the 1st", on: "2027-02-05"), "2027-03-01")
        XCTAssertEqual(try set("every month on the 1st", on: "2027-02-05", keeping: true), "2027-02-05")
        XCTAssertEqual(try set("every month on the 1st", on: "2027-02-01"), "2027-02-01", "late, and still that one")
        XCTAssertEqual(try set("every month on the 1st", on: "2027-01-20"), "2027-03-01", "not into what has gone by")
        XCTAssertEqual(try set("every month on the 1st", on: nil), "2027-03-01")
        XCTAssertEqual(try set("every month", on: "2027-02-05"), "2027-02-05")
    }

    func testASubtaskDoesNotRepeatOnItsOwn() throws {
        let id = try add("every day", on: "2027-02-01")
        let parent = Todo(title: "Parent")
        try write { db in
            try TodoRepository.insert(db, parent)
            var todo = try XCTUnwrap(try TodoRepository.fetch(db, id: id))
            todo.parentID = parent.id
            try TodoRepository.update(db, todo)
            XCTAssertNil(try TodoRepository.fetch(db, id: id)?.repeatRule)
        }
    }

    @MainActor
    func testUndoTakesBackBothAndRedoMakesBoth() async throws {
        let id = try add("every day", on: "2027-02-01", tags: ["a"])
        try write { try TodoRepository.insert($0, Todo(title: "Step", parentID: id)) }
        let model = AppModel(database: database)
        let undo = UndoManager()
        model.undoManager = undo
        model.toggleCompleted(id)
        let next = TodoRepository.successorID(of: id)
        XCTAssertEqual(try open().map(\.id), [next])
        undo.undo()
        XCTAssertEqual(try open().map(\.id), [id])
        XCTAssertEqual(try write { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM task") }, 2)
        undo.redo()
        XCTAssertEqual(try open().map(\.id), [next])
        XCTAssertEqual(try open().first?.children.count, 1)
        XCTAssertEqual(try open().first?.tags.map(\.name), ["a"])
    }
}
