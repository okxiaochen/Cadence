import Foundation
import GRDB

/// The menu bar's data. A window anchored on *today* rather than on whatever
/// the calendar view happens to be showing.
extension AppModel {

    /// Forward to the horizon, and backwards without limit.
    ///
    /// It used to start at today, which meant nothing from an earlier day was
    /// ever fetched — so the Overdue section could not fill, however the
    /// grouping was written. A bounded lookback would only move the problem:
    /// a task three months late is still late, and dropping it silently is the
    /// failure the section exists to prevent. The blocks query is told
    /// `openOnly` so the cost tracks outstanding work, not history.
    var agendaRange: DateInterval {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        let end = calendar.date(byAdding: .day, value: AgendaBuilder.upcomingDays + 1, to: today)
            ?? today.addingTimeInterval(86_400)
        return DateInterval(start: .distantPast, end: end)
    }

    func restartAgendaObservation() {
        agendaAnchorDay = Calendar.current.startOfDay(for: Date())
        let range = agendaRange

        let observation = ValueObservation.tracking { db in
            AgendaSnapshot(
                blocks: try TodoRepository.scheduledBlocks(db, in: range, openOnly: true),
                allDay: try TodoRepository.allDay(db, in: range)
            )
        }
        agendaCancellable = observation.start(
            in: database.writer,
            onError: { [weak self] error in
                MainActor.assumeIsolated { self?.errorMessage = error.localizedDescription }
            },
            onChange: { [weak self] snapshot in
                MainActor.assumeIsolated {
                    self?.agendaItems = AgendaBuilder.items(
                        blocks: snapshot.blocks,
                        allDay: snapshot.allDay
                    )
                }
            }
        )
    }

    /// Rebuilds the window when the date rolls over, so "Today" does not go on
    /// meaning yesterday in an app that has been left running.
    func refreshAgendaIfDayChanged() {
        let today = Calendar.current.startOfDay(for: Date())
        guard today != agendaAnchorDay else { return }
        restartAgendaObservation()
        // "Today" is in what the lists and their counts ask the database for,
        // and nothing in the database changes at midnight.
        restartListObservation()
        startCatalogObservation()
    }

    /// What the popover shows while it is pointed at a schedule.
    func agendaSections(now: Date = Date()) -> [AgendaSection] {
        AgendaBuilder.days(menuBarScope.agendaDays ?? 0, from: agendaItems, now: now)
    }

    /// Open work left for today, and for the `days` after it when asked, for
    /// the status item.
    ///
    /// `includingOverdue` follows the agenda's own Overdue section: with it
    /// collapsed the badge counts only what is still ahead today, so putting
    /// the section away actually puts the number away too.
    func todayRemainingCount(
        includingOverdue: Bool = true,
        days: Int = 0,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> Int {
        let end = calendar.date(
            byAdding: .day, value: days + 1, to: calendar.startOfDay(for: now)
        ) ?? now
        return agendaItems.filter { item in
            guard item.day < end, !item.todo.isCompleted else { return false }
            return includingOverdue || !item.isOverdue(now, calendar: calendar)
        }.count
    }

    func todayCountLabel(includingOverdue: Bool = true) -> String {
        let count = todayRemainingCount(includingOverdue: includingOverdue)
        return count == 0 ? "" : "\(count)"
    }

    /// What the status item says. A running clock displaces the count: while
    /// something is being timed it is the only number worth the width, and the
    /// label stays as bounded as the count it replaces — minutes for the first
    /// hour, then `1h 05m`. Several at once show the longest, with how many
    /// others are going, because a menu bar has no room for a list.
    ///
    /// The count is of whatever list the popover is pointed at. Keeping it on
    /// today while the popover showed a project was defended as "the badge
    /// should mean one thing", and it does not survive looking at: the badge
    /// and the list open an inch apart and plainly claim to be about each
    /// other, so two different numbers there is the app contradicting itself
    /// rather than reporting two facts.
    func menuBarLabel(includingOverdue: Bool = true) -> String {
        guard isTimingAnything else {
            return AppModel.statusItemCount(
                scope: menuBarScope,
                scopedRows: menuBarScope.agendaDays.map {
                    todayRemainingCount(includingOverdue: includingOverdue, days: $0)
                } ?? menuBarRows.count,
                todayRemaining: todayRemainingCount(includingOverdue: includingOverdue)
            )
        }
        let minutes = max(0, longestRunningSeconds / 60)
        let elapsed = minutes < 60
            ? "\(minutes)m"
            : String(format: "%dh %02dm", minutes / 60, minutes % 60)
        return runningEntries.count > 1 ? "\(elapsed) ×\(runningEntries.count)" : elapsed
    }

    /// Pure, so the rule can be stated once and tested: the badge counts the
    /// list the popover is pointed at, and an empty list shows nothing rather
    /// than a zero — a zero is a thing to read, and there is nothing to read.
    nonisolated static func statusItemCount(
        scope: MenuBarScope,
        scopedRows: Int,
        todayRemaining: Int
    ) -> String {
        let count: Int
        switch scope {
        case .agenda: count = todayRemaining
        case .list: count = scopedRows
        }
        return count == 0 ? "" : "\(count)"
    }

    /// Timing is a different state from "here is your day", so the icon says so
    /// rather than leaving the number to carry it alone.
    var menuBarSymbol: String {
        isTimingAnything ? "stopwatch.fill" : "calendar.day.timeline.left"
    }

    /// What the menu bar header reports about today.
    func agendaFocus(now: Date = Date()) -> AgendaBuilder.Focus {
        AgendaBuilder.focus(in: agendaItems, now: now)
    }
}

private struct AgendaSnapshot: Equatable {
    var blocks: [ScheduledBlock]
    var allDay: [TodoDetail]
}

// MARK: - The menu bar's other lists

extension AppModel {

    /// What the popover is pointed at. Writing it restarts the query behind it.
    ///
    /// Held on `Preferences` so it survives a relaunch, but set through here
    /// for the same reason `showsOverdue` is: the rows come from an
    /// observation that has to be torn down and rebuilt, and nothing watching
    /// `Preferences` alone would do that.
    var menuBarScope: MenuBarScope {
        get { Preferences.shared.menuBarScope }
        set {
            guard newValue != Preferences.shared.menuBarScope else { return }
            Preferences.shared.menuBarScope = newValue
            menuBarRows = []
            restartMenuBarObservation()
        }
    }

    /// Open work in the chosen list, newest commitments first. Empty while the
    /// scope is a schedule, which has its own observation already.
    ///
    /// A separate query rather than a reuse of `query`: the window's list
    /// follows what you clicked in the sidebar, and the menu bar must not move
    /// when you click something there — the whole point of it is that it says
    /// the same thing whatever the app is showing.
    func restartMenuBarObservation() {
        guard menuBarScope.agendaDays == nil, case .list(let selection) = menuBarScope else {
            menuBarCancellable = nil
            menuBarRows = []
            return
        }

        var scoped = TodoQuery(selection: selection)
        scoped.showsOverdue = Preferences.shared.showsOverdue
        let query = scoped

        let observation = ValueObservation.tracking { db in
            try TodoRepository.fetchDetails(db, query: query)
        }
        menuBarCancellable = observation.start(
            in: database.writer,
            onError: { [weak self] error in
                MainActor.assumeIsolated { self?.errorMessage = error.localizedDescription }
            },
            onChange: { [weak self] rows in
                MainActor.assumeIsolated { self?.menuBarRows = rows }
            }
        )
    }

    /// The scope's name, for the switcher and the empty state.
    var menuBarScopeTitle: String {
        switch menuBarScope {
        case .agenda: "Today"
        case .list(.smart(.upcoming)): TodoQuery.glanceTitle
        case .list(.smart(let list)): list.title
        case .list(.project(let id)): projects.first { $0.id == id }?.name ?? "Project"
        case .list(.tag(let id)): tags.first { $0.id == id }.map { "#\($0.name)" } ?? "Tag"
        }
    }

    /// What a task typed into the menu bar's own composer should inherit.
    ///
    /// The popover has a list of its own now, and the thing you add to a list
    /// has to land in it: adding to a project from here files it there, adding
    /// to Today dates it today. Before this it inherited the *window's* list,
    /// so a task added from the agenda while the window sat on a project got
    /// that project and no date, and showed up in neither place.
    var menuBarCaptureContext: CaptureContext {
        let selection: SidebarSelection
        switch menuBarScope {
        case .agenda: selection = .smart(.today)
        case .list(let scoped): selection = scoped
        }

        var context = CaptureContext(dueAt: AppModel.defaultDate(for: selection))
        switch selection {
        case .project(let id):
            context.projectID = id
        case .tag(let id):
            if let tag = tags.first(where: { $0.id == id }) { context.tagNames = [tag.name] }
        case .smart:
            break
        }
        return context
    }

    /// A project or tag can be deleted while the menu bar is pointed at it,
    /// and a popover showing an empty list with a dead name on it is a worse
    /// answer than going back to the agenda.
    func dropMenuBarScopeIfGone() {
        switch menuBarScope {
        case .agenda, .list(.smart):
            return
        case .list:
            let alive = menuBarScope.stillExists(
                projectIDs: Set(projects.map(\.id)),
                tagIDs: Set(tags.map(\.id))
            )
            if !alive { menuBarScope = .agenda }
        }
    }

    /// Rows for the chosen list, in the order the eye wants them.
    func menuBarScopedRows() -> [TodoDetail] { menuBarRows.sortedForMenuBar() }

    /// What the header says when the popover is pointed at a list rather than
    /// the agenda.
    ///
    /// It used to go on reporting today whatever was below it, which left a
    /// number sitting directly above a list it did not describe: switch to a
    /// project and "3 still open" still meant today's three. "Now" and "Up
    /// next" have nothing to say about a project — most of it has no time on
    /// it — so the header answers the question the list raises instead: how
    /// much is in here, and how much of it is late.
    func menuBarScopeSummary(now: Date = Date(), calendar: Calendar = .current) -> ScopeSummary {
        guard let days = menuBarScope.agendaDays else {
            return ScopeSummary(rows: menuBarRows, now: now, calendar: calendar)
        }
        let all = todayRemainingCount(includingOverdue: true, days: days, now: now, calendar: calendar)
        let ahead = todayRemainingCount(includingOverdue: false, days: days, now: now, calendar: calendar)
        return Preferences.shared.showsOverdue
            ? ScopeSummary(total: all, late: all - ahead)
            : ScopeSummary(total: ahead, late: 0)
    }

    /// Pure, so what the header says can be tested without a database or the
    /// person's own menu bar setting.
    struct ScopeSummary: Equatable {
        var total: Int
        var late: Int

        init(total: Int, late: Int) {
            self.total = total
            self.late = late
        }

        init(rows: [TodoDetail], now: Date = Date(), calendar: Calendar = .current) {
            let today = calendar.startOfDay(for: now)
            total = rows.count
            late = rows.filter { detail in
                guard let date = detail.menuBarSortDate else { return false }
                return calendar.startOfDay(for: date) < today
            }.count
        }

        var text: String {
            guard total > 0 else { return "Nothing here" }
            let open = total == 1 ? "1 open" : "\(total) open"
            return late > 0 ? "\(open) · \(late) late" : open
        }

        var isEmpty: Bool { total == 0 }
    }
}

extension Array where Element == TodoDetail {
    /// Dated work first and in date order, undated last.
    ///
    /// Sorted here rather than in SQL because "has a block on Tuesday" and "is
    /// due on Tuesday" are one ordering to the eye and two columns to the
    /// database — and a project list mixes both freely.
    func sortedForMenuBar() -> [TodoDetail] {
        sorted { lhs, rhs in
            switch (lhs.menuBarSortDate, rhs.menuBarSortDate) {
            case let (l?, r?): l != r ? l < r : lhs.todo.sortOrder < rhs.todo.sortOrder
            case (_?, nil): true
            case (nil, _?): false
            case (nil, nil): lhs.todo.sortOrder < rhs.todo.sortOrder
            }
        }
    }
}

extension TodoDetail {
    /// When this wants attention: the block it is in if it has one, otherwise
    /// the day it is due. Nil for work with neither, which sinks to the bottom.
    var menuBarSortDate: Date? { blocks.first?.startAt ?? todo.dueAt }
}
