import Foundation

/// A calendar event from the system, flattened to what the grid needs.
/// Never persisted — Apple Calendar is read-only for us (SPEC.md §2).
struct BusyEvent: Identifiable, Hashable {
    var id: String
    var title: String
    var start: Date
    var end: Date
    var isAllDay: Bool
    var calendarID: String
    var calendarTitle: String
    var colorHex: String

    var interval: DateInterval { DateInterval(start: start, end: min(end, start.addingTimeInterval(86_400 * 2))) }
}

struct CalendarSource: Identifiable, Hashable {
    var id: String
    var title: String
    var colorHex: String
}
