import XCTest
@testable import Cadence

/// What a widget may see and do, which is two lists and the ticks on them.
@MainActor
final class WidgetAccessTests: XCTestCase {
    private var folder: URL!
    private var ledger: DeviceLedger!
    private var database: AppDatabase!
    private var access: WidgetAccess!
    private let calendar = Calendar.current
    /// Ten in the morning, wherever this runs.
    private var now = Calendar.current.date(from: DateComponents(year: 2026, month: 8, day: 5, hour: 10))!
    private let phone = DeviceLedger.Device(id: "phone", name: "iPhone · Safari", hash: "x", added: Date(), lastSeen: Date())

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("widgets-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        ledger = DeviceLedger(besideDatabaseAt: folder.appendingPathComponent("cadence.sqlite").path)
        try ledger.write(.init(devices: [phone]))
        database = try AppDatabase.inMemory()
        access = WidgetAccess(ledger: ledger, database: database) { [unowned self] in self.now }
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: folder) }

    private func connected() throws -> (key: String, widget: WidgetAccess.Widget) {
        let key = try XCTUnwrap(try access.redeem(access.offer(for: phone)))
        return (key, try XCTUnwrap(access.widget(authorization: "Bearer " + key)))
    }

    private func day(_ days: Int, _ hour: Int = 0) -> Date {
        calendar.date(byAdding: .hour, value: hour, to: calendar.date(byAdding: .day, value: days, to: calendar.startOfDay(for: now))!)!
    }

    @discardableResult
    private func insert(_ title: String, _ due: Date? = nil, hour: Int? = nil, status: TodoStatus = .todo) throws -> String {
        try database.writer.write { db in
            let todo = try TodoRepository.insert(db, Todo(title: title, status: status, dueAt: due))
            if let due, let hour {
                let start = calendar.date(byAdding: .hour, value: hour, to: due)!
                try TodoRepository.insertBlock(db, TimeBlock(taskID: todo.id, startAt: start, endAt: start.addingTimeInterval(1800)))
            }
            return todo.id
        }
    }

    private func status(_ id: String) throws -> TodoStatus? {
        try database.writer.read { db in try TodoRepository.fetch(db, id: id)?.status }
    }

    private func titles(_ answer: WidgetAccess.Answer) -> [String] { answer.days.flatMap(\.items).map(\.title) }

    // MARK: - Who gets in

    func testACodeWorksOnceAndNotForLong() async throws {
        let code = access.offer(for: phone)
        XCTAssertNotNil(try access.redeem(code))
        XCTAssertNil(try access.redeem(code), "used")

        let late = access.offer(for: phone)
        now.addTimeInterval(WidgetAccess.offerLasts + 1)
        XCTAssertNil(try access.redeem(late), "too late")
        XCTAssertNil(try access.redeem(""))
    }

    func testTheKeyIsNotKeptAndOpensNothingElse() async throws {
        let (key, widget) = try connected()
        XCTAssertEqual(widget.name, "iPhone")
        let written = try String(contentsOf: ledger.file, encoding: .utf8)
        XCTAssertFalse(written.contains(key))
        for wrong in [nil, "", "Bearer ", "Bearer x", key, "Basic " + key] {
            XCTAssertNil(access.widget(authorization: wrong))
        }
        let agents = AgentAccess(ledger: ledger, address: "https://tasks.example.com")
        XCTAssertNil(agents.agent(authorization: "Bearer " + key), "a widget is not an AI")
        XCTAssertFalse(ledger.read().devices.contains { $0.hash == DeviceLedger.hash(key) }, "nor a device")
    }

    func testAPhoneHasOneWidgetAndItGoesWithThePhone() async throws {
        let first = try connected()
        let second = try connected()
        XCTAssertNil(access.widget(authorization: "Bearer " + first.key), "set up again, the old key goes")
        XCTAssertEqual(access.widgets.count, 1)

        access.remove(second.widget.id)
        XCTAssertNil(access.widget(authorization: "Bearer " + second.key), "removed by itself")

        let third = try connected()
        let code = access.offer(for: phone)
        try ledger.change { $0.devices = [] }
        XCTAssertNil(access.widget(authorization: "Bearer " + third.key), "a lost phone is one Remove")
        XCTAssertTrue(access.widgets.isEmpty)
        XCTAssertNil(try access.redeem(code), "nor by a code it had asked for already")
    }

    /// A list written by an older Cadence must still let its devices in.
    func testAListFromBeforeThereWereWidgetsStillReads() async throws {
        try Data(#"{"devices":[]}"#.utf8).write(to: ledger.file)
        XCTAssertNil(ledger.read().widgets)
    }

    // MARK: - What it draws

    func testItSaysWhatTheListsSay() async throws {
        let widget = try connected().widget
        try insert("Late", day(-2))
        try insert("Afternoon", day(0), hour: 14)
        try insert("Some time today", day(0))
        try insert("Morning gone", day(0), hour: 8)
        try insert("Tomorrow", day(1), hour: 9)
        try insert("Sunday", day(4))
        try insert("Far off", day(20))
        try insert("Undated")

        let today = try access.tasks(.today, showsOverdue: true, for: widget)
        XCTAssertEqual(today.days.map(\.title), ["Past Due", "Today"])
        XCTAssertEqual(today.days[1].items.map(\.title), ["Some time today", "Morning gone", "Afternoon"])
        XCTAssertEqual([today.count, today.late], [4, 1])
        XCTAssertEqual(today.next?.title, "Afternoon", "the next thing with an hour")
        XCTAssertEqual(today.next?.when, Format.time(day(0, 14)))

        let week = try access.tasks(.upcoming, showsOverdue: true, for: widget)
        XCTAssertEqual(week.count, 6)
        XCTAssertFalse(titles(week).contains("Far off") || titles(week).contains("Undated"))
        XCTAssertEqual(week.days.map(\.title), ["Past Due", "Today", "Tomorrow", "Sun, Aug 9"])
        XCTAssertEqual(week.days[2].items[0].when, "Tomorrow")
        XCTAssertEqual(week.days[2].items[0].time, Format.time(day(1, 9)))
        XCTAssertEqual(week.days[3].items[0].when, "Sun")

        let without = try access.tasks(.upcoming, showsOverdue: false, for: widget)
        XCTAssertFalse(titles(without).contains("Late"))
        XCTAssertEqual([without.count, without.late], [5, 0])
    }

    func testWorkInHandWithNoDayIsTodays() async throws {
        let widget = try connected().widget
        try insert("In hand", status: .doing)
        for list in [WidgetAccess.List.today, .upcoming] {
            XCTAssertEqual(try access.tasks(list, showsOverdue: true, for: widget).days.map(\.title), ["Today"])
        }
    }

    func testAnEmptyDayIsNothingAndNotAnError() async throws {
        let answer = try access.tasks(.today, showsOverdue: true, for: try connected().widget)
        XCTAssertEqual(answer.count, 0)
        XCTAssertTrue(answer.days.isEmpty)
        XCTAssertNil(answer.next)
    }

    // MARK: - Ticking

    func testATickStaysInSightAndCanBeTakenBack() async throws {
        let widget = try connected().widget
        let id = try insert("Post the letter", day(0))
        XCTAssertTrue(try access.setDone(id, true, for: widget))
        XCTAssertEqual(try status(id), .done)

        var answer = try access.tasks(.today, showsOverdue: true, for: widget)
        XCTAssertEqual(answer.count, 0, "it is done, and is not counted")
        XCTAssertEqual(answer.days.first?.items.first?.done, true, "but it is still there to be pressed again")
        XCTAssertNil(answer.next, "and is not what comes next")

        XCTAssertTrue(try access.setDone(id, false, for: widget))
        XCTAssertEqual(try status(id), .todo)

        XCTAssertTrue(try access.setDone(id, true, for: widget))
        now.addTimeInterval(WidgetAccess.tickLasts + 1)
        answer = try access.tasks(.today, showsOverdue: true, for: widget)
        XCTAssertTrue(answer.days.isEmpty, "ten minutes on it has gone")
        XCTAssertFalse(try access.setDone(id, false, for: widget), "and is not the widget's to bring back")
        XCTAssertEqual(try status(id), .done)
    }

    func testItCanOnlyTickWhatItShows() async throws {
        let widget = try connected().widget
        let far = try insert("Far off", day(30)), undated = try insert("Undated")
        let done = try insert("Done elsewhere", day(0), status: .done)
        for id in [far, undated, "nothing", ""] { XCTAssertFalse(try access.setDone(id, true, for: widget)) }
        XCTAssertFalse(try access.setDone(done, false, for: widget), "it did not tick that")
        XCTAssertEqual(try status(far), .todo)
        XCTAssertEqual(try status(done), .done)
    }

    // MARK: - The script

    func testTheScriptIsAZipOfWhatIsInTheApp() async throws {
        XCTAssertEqual(StoredZip.crc32(Data("123456789".utf8)), 0xCBF4_3926, "the number everybody checks with")
        let zip = try XCTUnwrap(WidgetAccess.script())
        XCTAssertEqual(zip.prefix(4), Data([0x50, 0x4B, 3, 4]))
        XCTAssertNotNil(zip.range(of: Data("Widget.present".utf8)))
        XCTAssertNil(zip.range(of: Data("xiaochen".utf8)), "nothing about anybody's server")
    }
}
