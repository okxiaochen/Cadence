import XCTest
@testable import Cadence

/// The meetings a Mac tells its server about.
@MainActor
final class SharedCalendarTests: XCTestCase {
    private var folder: URL!
    private var database: URL { folder.appendingPathComponent("cadence.sqlite") }
    private let noon = Date(timeIntervalSince1970: 1_800_000_000)

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("calendar-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: folder) }

    private func made() -> SharedCalendar {
        let calendar = SharedCalendar()
        calendar.open(besideDatabaseAt: database)
        return calendar
    }

    private func event(_ title: String, hours: Double = 0) -> SharedEvent {
        let start = noon.addingTimeInterval(hours * 3600)
        return .init(title: title, start: start, end: start.addingTimeInterval(1800), isAllDay: false, color: "#FF0000")
    }

    func testItIsStillThereAfterARestartAndIsItsOwnersAlone() async throws {
        made().take([event("Standup")], from: "mac")
        XCTAssertEqual(made().events.map(\.title), ["Standup"])
        let mode = try FileManager.default.attributesOfItem(atPath: folder.appendingPathComponent("calendar.json").path)[.posixPermissions]
        XCTAssertEqual((mode as? NSNumber)?.intValue, 0o600)
    }

    func testWhatIsSentReplacesWhatWasAndNothingTakesItBack() async {
        let calendar = made()
        calendar.take([event("Standup"), event("Lunch", hours: 1)], from: "mac")
        calendar.take([event("Lunch", hours: 1)], from: "mac")
        XCTAssertEqual(calendar.events.map(\.title), ["Lunch"])
        calendar.take([], from: "mac")
        XCTAssertEqual(calendar.events, [])
        XCTAssertEqual(made().events, [])
    }

    func testTheSameMeetingFromTwoMacsIsOneMeeting() async {
        let calendar = made()
        calendar.take([event("Standup"), event("Mine", hours: 1)], from: "one")
        calendar.take([event("Standup")], from: "two")
        XCTAssertEqual(calendar.events.map(\.title), ["Standup", "Mine"])
        calendar.keepOnly(["two"])
        XCTAssertEqual(calendar.events.map(\.title), ["Standup"], "a removed Mac left its meetings behind")
    }
}
