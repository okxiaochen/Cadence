import EventKit
import Foundation
import Observation

/// Read-only EventKit access: authorization, a busy-event fetch for a date
/// range, and a refresh when the system store changes underneath us.
@MainActor
@Observable
final class EventKitService {
    enum Access: Equatable {
        case unknown, denied, authorized
    }

    /// Our own published calendar, excluded from the busy overlay.
    var managedCalendarID: String?

    /// Called on every change to the system store, events and reminders
    /// alike — including the ones our own syncs make, so whatever listens has
    /// to be idempotent.
    @ObservationIgnored var onStoreChanged: (() -> Void)?

    private(set) var access: Access = .unknown
    private(set) var events: [BusyEvent] = []
    private(set) var sources: [CalendarSource] = []

    let store = EKEventStore()
    /// Written once on the main actor in `init` and only read from `deinit`,
    /// which is nonisolated — hence the opt-out.
    private nonisolated(unsafe) var observer: NSObjectProtocol?
    private var lastRange: DateInterval?

    init() {
        refreshAuthorization()
        observer = NotificationCenter.default.addObserver(
            forName: .EKEventStoreChanged,
            object: store,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.reload()
                self?.onStoreChanged?()
            }
        }
    }

    deinit {
        if let observer { NotificationCenter.default.removeObserver(observer) }
    }

    private func refreshAuthorization() {
        switch EKEventStore.authorizationStatus(for: .event) {
        case .fullAccess: access = .authorized
        case .denied, .restricted: access = .denied
        default: access = .unknown
        }
    }

    /// Prompts on first call. Safe to call repeatedly.
    func requestAccess() async {
        do {
            let granted = try await store.requestFullAccessToEvents()
            access = granted ? .authorized : .denied
        } catch {
            access = .denied
        }
        if access == .authorized {
            loadSources()
            reload()
        }
    }

    func loadSources() {
        guard access == .authorized else { return }
        sources = store.calendars(for: .event)
            .filter { $0.calendarIdentifier != managedCalendarID }
            .map { calendar in
                CalendarSource(
                    id: calendar.calendarIdentifier,
                    title: calendar.title,
                    colorHex: Self.hex(from: calendar.cgColor)
                )
            }
            .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    /// Fetches busy events for `range`, skipping calendars the user hid.
    func load(range: DateInterval, hiddenCalendarIDs: Set<String>) {
        lastRange = range
        events = fetch(range: range, hiddenCalendarIDs: hiddenCalendarIDs)
    }

    /// The same, without putting it on the calendar: `SyncEngine` reads further
    /// ahead than the week on screen.
    func fetch(range: DateInterval, hiddenCalendarIDs: Set<String>) -> [BusyEvent] {
        guard access == .authorized else { return [] }
        if sources.isEmpty { loadSources() }

        let calendars = store.calendars(for: .event)
            .filter { !hiddenCalendarIDs.contains($0.calendarIdentifier) }
            // Our own events are already known to us as blocks; counting them
            // again would make every scheduled task conflict with itself.
            .filter { $0.calendarIdentifier != managedCalendarID }
        guard !calendars.isEmpty else { return [] }

        let predicate = store.predicateForEvents(
            withStart: range.start,
            end: range.end,
            calendars: calendars
        )
        return store.events(matching: predicate)
            .filter { $0.status != .canceled }
            .map { event in
                BusyEvent(
                    id: event.eventIdentifier ?? UUID().uuidString,
                    title: event.title ?? "Busy",
                    start: event.startDate,
                    end: event.endDate,
                    isAllDay: event.isAllDay,
                    calendarID: event.calendar.calendarIdentifier,
                    calendarTitle: event.calendar.title,
                    colorHex: Self.hex(from: event.calendar.cgColor)
                )
            }
            .sorted { $0.start < $1.start }
    }

    /// Where an event is, who is coming and what it says. One of a series has
    /// the id of all of them, so the one meant is the one that starts then.
    func details(id: String, start: Date) -> EventDetails? {
        guard access == .authorized else { return nil }
        let predicate = store.predicateForEvents(
            withStart: start.addingTimeInterval(-1), end: start.addingTimeInterval(60), calendars: nil
        )
        guard let event = store.events(matching: predicate).first(where: {
            $0.eventIdentifier == id && abs($0.startDate.timeIntervalSince(start)) < 1
        }) else { return nil }
        return EventDetails(
            location: event.location ?? "",
            url: event.url?.absoluteString ?? "",
            notes: event.notes ?? "",
            people: (event.attendees ?? []).compactMap(\.name)
        )
    }

    private func reload() {
        guard let lastRange else { return }
        load(range: lastRange, hiddenCalendarIDs: Preferences.shared.hiddenCalendarIDs)
    }

    /// Timed events only — all-day events are shown in the top lane but do not
    /// make the whole day unavailable.
    var busyIntervals: [DateInterval] {
        FreeBusy.merge(
            events
                .filter { !$0.isAllDay && $0.end > $0.start }
                .map { DateInterval(start: $0.start, end: $0.end) }
        )
    }

    private static func hex(from color: CGColor?) -> String {
        guard let components = color?.components, components.count >= 3 else { return "#8E8E93" }
        let r = Int((components[0] * 255).rounded())
        let g = Int((components[1] * 255).rounded())
        let b = Int((components[2] * 255).rounded())
        return String(format: "#%02X%02X%02X", r, g, b)
    }
}
