#if !canImport(AppKit)
import Foundation
import Observation

// What the app gets from macOS and a server has to do without. Each stands in
// for the real thing under its own name, so that `AppModel` and the page's
// bridge are the same source on both and not two versions of it.

/// Undo, one registration to a step.
///
/// Foundation on Linux has no `UndoManager`. This is the part of it `AppModel`
/// uses, and simpler than the original in the one respect that has cost time:
/// nothing is grouped by event, because there are no events. A group is only
/// ever one somebody opened by name.
final class UndoManager {
    private struct Step {
        var name: String
        var work: [() -> Void]
    }

    private enum Phase { case normal, undoing, redoing }

    private var undoing: [Step] = []
    private var redoing: [Step] = []
    private var phase = Phase.normal
    private var gathering: Step?
    private var depth = 0
    private(set) var undoActionName = ""

    /// Accepted and ignored: see above.
    var groupsByEvent = false

    var canUndo: Bool { !undoing.isEmpty }
    var canRedo: Bool { !redoing.isEmpty }

    func setActionName(_ name: String) { undoActionName = name }

    func registerUndo<Target: AnyObject>(withTarget target: Target, handler: @escaping (Target) -> Void) {
        let work = { [weak target] in
            if let target { handler(target) }
        }
        if depth > 0 { gathering?.work.append(work) } else { file(Step(name: undoActionName, work: [work])) }
    }

    func beginUndoGrouping() {
        if depth == 0 { gathering = Step(name: undoActionName, work: []) }
        depth += 1
    }

    func endUndoGrouping() {
        guard depth > 0 else { return }
        depth -= 1
        guard depth == 0, let step = gathering else { return }
        gathering = nil
        if !step.work.isEmpty { file(step) }
    }

    private func file(_ step: Step) {
        switch phase {
        case .normal:
            undoing.append(step)
            redoing = []
            // Nobody takes back the two-hundredth thing, and a server runs
            // for months: each step holds copies of the tasks it changed.
            if undoing.count > 200 { undoing.removeFirst() }
        case .undoing:
            redoing.append(step)
        case .redoing:
            undoing.append(step)
        }
    }

    func undo() {
        if depth > 0 { endUndoGrouping() }
        run(.undoing, undoing.popLast())
    }

    func redo() { run(.redoing, redoing.popLast()) }

    private func run(_ phase: Phase, _ step: Step?) {
        guard let step else { return }
        self.phase = phase
        // Last in, first out, and all of it one step the other way.
        beginUndoGrouping()
        step.work.reversed().forEach { $0() }
        endUndoGrouping()
        self.phase = .normal
    }
}

/// Apple Calendar and Reminders belong to a Mac. A Mac that syncs with this
/// server goes on mirroring to its own; nothing here pretends to. What its
/// calendars say is here if it has chosen to send it (`SharedCalendar`).
@MainActor
@Observable
final class EventKitService {
    enum Access: Equatable { case unknown, denied, authorized }

    struct Store {}

    var managedCalendarID: String?
    @ObservationIgnored var onStoreChanged: (() -> Void)?
    /// `denied`, so the calendar offers no button for asking.
    let access: Access = .denied
    /// Worked out when asked for, so that what a Mac has just sent is drawn on
    /// every device that is open.
    var events: [BusyEvent] {
        guard let range else { return [] }
        return SharedCalendar.shared.events.filter { $0.start < range.end && $0.end >= range.start }
    }
    var busyIntervals: [DateInterval] {
        FreeBusy.merge(events.filter { !$0.isAllDay && $0.end > $0.start }.map { DateInterval(start: $0.start, end: $0.end) })
    }
    private var range: DateInterval?
    let store = Store()

    func load(range: DateInterval, hiddenCalendarIDs: Set<String>) {
        if self.range != range { self.range = range }
    }
    func requestAccess() async {}
    /// A Mac sends when a meeting is and what it is called, and no more.
    func details(id: String, start: Date) -> EventDetails? { nil }
}

@MainActor
final class CalendarSyncService {
    struct Report { let isEmpty = true }

    let isEnabled = false
    let managedCalendarID: String? = nil
    let lastError: String? = nil

    init(store: EventKitService.Store, database: AppDatabase) {}
    func reconcile() -> Report { Report() }
}

@MainActor
final class RemindersSyncService {
    struct Handlers {
        var complete: ([String]) -> Void
        var capture: ([CapturedReminder]) -> [String]
    }

    let isEnabled = false
    let access: EventKitService.Access = .denied
    let lastError: String? = nil

    init(store: EventKitService.Store, database: AppDatabase) {}
    func reconcile(_ handlers: Handlers, asked: Bool) async {}
}
#endif
