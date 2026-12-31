import Foundation
import Observation

/// What a Mac tells its server about the calendars on it.
///
/// Apple's calendars can be read by a Mac and by nothing else here, so an iPad
/// opening the server had a week with the meetings missing. The Mac sends what
/// it would draw itself — the calendars switched on in Settings › Calendars —
/// and only when it has been told to: the titles of somebody's meetings are not
/// tasks they chose to put on a server.
///
/// Not in the database, and so not synced: it is a copy of something that has
/// an owner already. It is replaced whole each time and thrown away when the
/// Mac that sent it is.
struct SharedEvent: Codable, Hashable {
    var title: String
    var start: Date
    var end: Date
    var isAllDay: Bool
    var color: String

    /// How much of the calendar is sent: last month, for looking back, and as
    /// far ahead as anybody plans in blocks of an hour.
    static func window(around now: Date, calendar: Calendar = .current) -> DateInterval {
        let today = calendar.startOfDay(for: now)
        return DateInterval(
            start: calendar.date(byAdding: .day, value: -31, to: today) ?? today,
            end: calendar.date(byAdding: .day, value: 120, to: today) ?? today
        )
    }
}

/// The server's end of it: what each Mac last sent.
@MainActor
@Observable
final class SharedCalendar {
    static let shared = SharedCalendar()

    /// Of every Mac together. Two Macs with one account have the same meetings
    /// and send them twice; they are drawn once.
    private(set) var events: [BusyEvent] = []
    @ObservationIgnored private var sent: [String: [SharedEvent]] = [:]
    @ObservationIgnored private var file: URL?

    /// Beside the database, readable by its owner alone, like the rest.
    func open(besideDatabaseAt path: URL) {
        file = path.deletingLastPathComponent().appendingPathComponent("calendar.json")
        sent = file.flatMap { try? Data(contentsOf: $0) }
            .flatMap { try? JSONDecoder().decode([String: [SharedEvent]].self, from: $0) } ?? [:]
        combine()
    }

    /// When somebody is busy, and nothing about with what: for a command, and
    /// for an AI using one. Nil if no Mac has said, which is not the same as
    /// there being no meetings.
    var asMeetings: ((DateInterval) -> [DateInterval])? {
        guard !sent.isEmpty else { return nil }
        let taken = FreeBusy.merge(events.filter { !$0.isAllDay && $0.end > $0.start }
            .map { DateInterval(start: $0.start, end: $0.end) })
        return { range in taken.filter { $0.start < range.end && $0.end > range.start } }
    }

    /// Everything this Mac has to say, in place of what it said before.
    /// Nothing at all is how it takes it back.
    func take(_ events: [SharedEvent], from device: String) {
        guard sent[device] ?? [] != events else { return }
        sent[device] = events.isEmpty ? nil : events
        combine()
        save()
    }

    /// A device taken off the list takes its calendar with it.
    func keepOnly(_ devices: Set<String>) {
        let kept = sent.filter { devices.contains($0.key) }
        guard kept.count != sent.count else { return }
        sent = kept
        combine()
        save()
    }

    private func combine() {
        events = Set(sent.values.joined())
            .sorted { ($0.start, $0.end, $0.title, $0.color) < ($1.start, $1.end, $1.title, $1.color) }
            .enumerated().map { index, event in
                BusyEvent(
                    id: "shared-\(index)", title: event.title, start: event.start,
                    // A grid cannot draw one that ends before it begins, and
                    // this came over a network.
                    end: max(event.start, event.end),
                    isAllDay: event.isAllDay, calendarID: "", calendarTitle: "", colorHex: event.color
                )
            }
    }

    private func save() {
        guard let file, let data = try? JSONEncoder().encode(sent) else { return }
        let aside = file.deletingLastPathComponent().appendingPathComponent(".calendar-\(UUID().uuidString)")
        guard FileManager.default.createFile(atPath: aside.path, contents: data, attributes: [.posixPermissions: 0o600]),
              rename(aside.path, file.path) == 0
        else { try? FileManager.default.removeItem(at: aside); return }
    }
}
