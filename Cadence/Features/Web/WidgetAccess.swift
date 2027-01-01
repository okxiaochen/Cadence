import Foundation
import GRDB

/// Tasks on a phone's Home Screen and Lock Screen, from a server.
///
/// A widget has to come from an app, and an app of our own would need an Apple
/// developer account or signing again every week. Scripting is an app that
/// draws a widget from a script, so Cadence brings the script: the server hands
/// it out, and it asks here for what to draw.
///
/// What it holds is a key, and the key is **neither a device's nor an AI's**.
/// It lives in somebody else's app, so it opens as little as will do: two lists
/// to read, and what is on them to tick. It cannot open the page, sync, see
/// meetings, add a task, or let anybody else in.
///
/// It belongs to the device it was set up from, and goes when that does: a
/// phone that has been lost is one Remove, not one and another to remember.
@MainActor
final class WidgetAccess {
    typealias Widget = DeviceLedger.Widget

    enum List: String { case today, upcoming }

    private let ledger: DeviceLedger
    private let database: AppDatabase
    private let now: () -> Date
    var note: (String) -> Void = { _ in }

    /// Codes on their way from the page to the script, by hash. Not written
    /// down: they last minutes.
    private var offers: [String: Offer] = [:]
    /// What each widget has ticked lately, so that it can go on showing it and
    /// take it back. A finger on a Home Screen is not always meant.
    private var ticked: [String: [String: Date]] = [:]
    private var saveSeenAfter: [String: Date] = [:]

    private struct Offer {
        var device: String
        var name: String
        var expires: Date
    }

    static let offerLasts: TimeInterval = 600
    static let tickLasts: TimeInterval = 600
    /// More than the largest widget has room for.
    static let mostItems = 24

    init(ledger: DeviceLedger, database: AppDatabase, now: @escaping () -> Date = Date.init) {
        self.ledger = ledger
        self.database = database
        self.now = now
    }

    // MARK: - Letting one in

    /// A code for the page to pass to the script, on the same phone. One at a
    /// time for each device.
    func offer(for device: DeviceLedger.Device) -> String {
        let code = DeviceLedger.randomToken(bytes: 24)
        offers = offers.filter { $0.value.expires > now() && $0.value.device != device.id }
        // "iPhone · Safari" is where it was set up, and not what it is.
        let name = device.name.components(separatedBy: " · ").first ?? device.name
        offers[DeviceLedger.hash(code)] = Offer(
            device: device.id, name: name, expires: now().addingTimeInterval(Self.offerLasts)
        )
        return code
    }

    /// The key, for a code that is good. Tried once.
    func redeem(_ code: String) throws -> String? {
        guard let offer = offers.removeValue(forKey: DeviceLedger.hash(code)), offer.expires > now() else { return nil }
        let key = DeviceLedger.randomToken(bytes: 32)
        let added = try ledger.change { contents -> Bool in
            guard contents.devices.contains(where: { $0.id == offer.device }) else { return false }
            // Set up again from the same phone, it takes the place of the last.
            contents.widgets = Self.alive(contents).filter { $0.device != offer.device } + [Widget(
                id: UUID().uuidString, name: offer.name, device: offer.device,
                hash: DeviceLedger.hash(key), added: now(), lastSeen: now()
            )]
            return true
        }
        guard added else { return nil }
        note("Connected the widget on \(offer.name).")
        return key
    }

    private static func alive(_ contents: DeviceLedger.Contents) -> [Widget] {
        let devices = Set(contents.devices.map(\.id))
        return (contents.widgets ?? []).filter { devices.contains($0.device) }
    }

    var widgets: [Widget] { Self.alive(ledger.read()) }

    /// Read from the list each time, so that one removed is out at once.
    func widget(authorization header: String?) -> Widget? {
        guard let header, header.lowercased().hasPrefix("bearer ") else { return nil }
        let hash = DeviceLedger.hash(header.dropFirst(7).trimmingCharacters(in: .whitespaces))
        return widgets.first { $0.hash == hash }
    }

    func saw(_ widget: Widget) {
        let now = now()
        guard now >= saveSeenAfter[widget.id, default: .distantPast] else { return }
        saveSeenAfter[widget.id] = now.addingTimeInterval(600)
        try? ledger.change { contents in
            guard let index = contents.widgets?.firstIndex(where: { $0.id == widget.id }) else { return }
            contents.widgets?[index].lastSeen = now
        }
    }

    func remove(_ id: String) {
        ticked[id] = nil
        try? ledger.change { $0.widgets?.removeAll { $0.id == id } }
    }

    // MARK: - What it draws

    /// Everything already in words, so that the script has nothing to work out
    /// and a phone in another time zone says what the Mac says.
    struct Answer: Encodable, Equatable {
        struct Day: Encodable, Equatable {
            var title: String
            var isLate: Bool
            var items: [Item]
        }
        struct Item: Encodable, Equatable {
            var id: String
            var title: String
            /// "2:00 PM", for one with an hour.
            var time: String?
            /// What to say beside it where there are no headings: its hour
            /// today, and otherwise its day.
            var when: String?
            var color: String?
            var done: Bool
        }
        struct Next: Encodable, Equatable {
            var title: String
            var when: String?
        }

        var list: String
        var title: String
        /// As many as the sidebar says.
        var count: Int
        var late: Int
        var days: [Day]
        var next: Next?
    }

    func tasks(_ list: List, showsOverdue: Bool, for widget: Widget, calendar: Calendar = .current) throws -> Answer {
        let now = now()
        let query = Self.query(list, showsOverdue: showsOverdue)
        let recent = (ticked[widget.id] ?? [:]).filter { now.timeIntervalSince($0.value) < Self.tickLasts }
        ticked[widget.id] = recent

        let (open, count, done) = try database.writer.read { db in
            let open = try TodoRepository.fetchDetails(db, query: query, now: now, calendar: calendar)
            let count = try TodoRepository.count(db, query: query, now: now, calendar: calendar)
            let done = try recent.keys.compactMap { try TodoRepository.fetchDetail(db, id: $0) }
                .filter { $0.todo.status == .done }
            return (open, count, done)
        }

        let end = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now)) ?? now
        var grouped: [DayBucket: [TodoDetail]] = [:]
        for detail in (open + done).sortedForMenuBar() {
            var bucket = DayBucket(for: detail.scheduleDate, now: now, calendar: calendar)
            // Being worked on, with no day or a later one: that is today's.
            if bucket == .none || (list == .today && (detail.scheduleDate ?? now) >= end) {
                bucket = DayBucket(for: now, now: now, calendar: calendar)
            }
            grouped[bucket, default: []].append(detail)
        }

        var room = Self.mostItems
        let ordered = grouped.sorted { $0.key.sortKey < $1.key.sortKey }
        let days = ordered.compactMap { bucket, details -> Answer.Day? in
            let items = details.prefix(room).map { item($0, in: bucket, now: now, calendar: calendar) }
            room -= items.count
            guard !items.isEmpty else { return nil }
            return Answer.Day(
                title: bucket.title(now: now, calendar: calendar), isLate: bucket == .pastDue, items: Array(items)
            )
        }
        return Answer(
            list: list.rawValue, title: list == .today ? "Today" : TodoQuery.glanceTitle, count: count,
            late: grouped[.pastDue, default: []].filter { !$0.todo.status.isTerminal }.count,
            days: days, next: next(in: ordered, now: now, calendar: calendar)
        )
    }

    private func item(_ detail: TodoDetail, in bucket: DayBucket, now: Date, calendar: Calendar) -> Answer.Item {
        let time = detail.blocks.map(\.startAt).min().map(Format.time)
        let when: String? = switch bucket {
        case .day(let day) where calendar.isDate(day, inSameDayAs: now): time
        case .day(let day):
            (calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: day).day ?? 0) == 1
                ? "Tomorrow" : day.formatted(.dateTime.locale(Region.locale).weekday(.abbreviated))
        case .pastDue:
            detail.scheduleDate.map { $0.formatted(.dateTime.locale(Region.locale).month(.abbreviated).day()) }
        default: detail.scheduleDate.map(Format.date)
        }
        return Answer.Item(
            id: detail.id, title: String(detail.todo.title.prefix(120)), time: time, when: when,
            color: detail.project?.colorHex, done: detail.todo.status == .done
        )
    }

    /// What a Lock Screen has room to say: the next thing with an hour today,
    /// or else the first thing there is.
    private func next(
        in ordered: [(key: DayBucket, value: [TodoDetail])], now: Date, calendar: Calendar
    ) -> Answer.Next? {
        let open = ordered.map { ($0.key, $0.value.filter { !$0.todo.status.isTerminal }) }
        let today = open.first { $0.0 == DayBucket(for: now, now: now, calendar: calendar) }
        let ahead = today?.1.first { ($0.blocks.map(\.endAt).max() ?? .distantPast) > now }
        guard let (bucket, detail) = ahead.map({ (today!.0, $0) })
            ?? today?.1.first.map({ (today!.0, $0) })
            ?? open.lazy.compactMap({ entry in entry.1.first.map { (entry.0, $0) } }).first
        else { return nil }
        let item = item(detail, in: bucket, now: now, calendar: calendar)
        return Answer.Next(title: item.title, when: item.when)
    }

    private static func query(_ list: List, showsOverdue: Bool) -> TodoQuery {
        // A week, like the menu bar: it is for a glance.
        TodoQuery(
            selection: .smart(list == .today ? .today : .upcoming),
            showsOverdue: showsOverdue, days: TodoQuery.glanceDays
        )
    }

    // MARK: - Ticking

    /// False when it is not one this widget could be showing. Overdue counts
    /// whatever the setting is: it may have been drawn before it was changed.
    func setDone(_ id: String, _ done: Bool, for widget: Widget, calendar: Calendar = .current) throws -> Bool {
        let now = now()
        let wasTicked = ticked[widget.id]?[id].map { now.timeIntervalSince($0) < Self.tickLasts } ?? false
        let changed = try database.writer.write { db -> Bool in
            if done {
                let shown = try TodoRepository.fetchDetails(
                    db, query: Self.query(.upcoming, showsOverdue: true), now: now, calendar: calendar
                )
                guard shown.contains(where: { $0.id == id }) else { return false }
                try TodoRepository.complete(db, id: id, now: now)
            } else {
                guard wasTicked, try TodoRepository.fetch(db, id: id)?.status == .done else { return false }
                try TodoRepository.setStatus(db, id: id, status: .todo, now: now)
            }
            return true
        }
        if changed { ticked[widget.id, default: [:]][id] = done ? now : nil }
        return changed
    }

    // MARK: - The script

    /// What Scripting imports: a zip of the files in `WebUI/widget`, made when
    /// it is asked for so that there is no second copy to go stale. There is
    /// nothing in it about this server; the page tells it that.
    static func script() -> Data? {
        let names = ["script.json", "index.tsx", "widget.tsx", "app_intents.tsx", "cadence.ts"]
        let files = names.compactMap { name in WebAssets.file(at: "widget/\(name)").map { (name, $0.data) } }
        return files.count == names.count ? StoredZip.make(files) : nil
    }
}

/// A zip with nothing squeezed. The files are a few kilobytes, and Linux has no
/// library for it that this already carries.
enum StoredZip {
    static func make(_ files: [(name: String, data: Data)]) -> Data {
        var out = Data(), directory = Data()
        for (name, data) in files {
            let start = out.count
            // Version, flags, not compressed, and midnight on the first day a
            // zip can say; the sum and the two sizes; how long the name is.
            let about = fields(
                (20, 2), (0, 2), (0, 2), (0, 2), (0x21, 2),
                (Int(crc32(data)), 4), (data.count, 4), (data.count, 4), (name.utf8.count, 2), (0, 2)
            )
            out += fields((0x0403_4b50, 4))
            out += about
            out += Data(name.utf8)
            out += data
            directory += fields((0x0201_4b50, 4), (20, 2))
            directory += about
            directory += fields((0, 2), (0, 2), (0, 2), (0, 4), (start, 4))
            directory += Data(name.utf8)
        }
        let end = fields(
            (0x0605_4b50, 4), (0, 2), (0, 2), (files.count, 2), (files.count, 2),
            (directory.count, 4), (out.count, 4), (0, 2)
        )
        out += directory
        out += end
        return out
    }

    /// Each number in so many bytes, the smallest part first.
    private static func fields(_ values: (value: Int, bytes: Int)...) -> Data {
        var out = Data()
        for (value, bytes) in values {
            for place in 0..<bytes { out.append(UInt8(truncatingIfNeeded: value >> (8 * place))) }
        }
        return out
    }

    static func crc32(_ data: Data) -> UInt32 {
        ~data.reduce(~UInt32(0)) { sum, byte in
            (0..<8).reduce(sum ^ UInt32(byte)) { value, _ in (value >> 1) ^ (value & 1 == 1 ? 0xEDB8_8320 : 0) }
        }
    }
}
