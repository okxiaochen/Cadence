import Foundation

// MARK: - Sidebar selection

enum SmartList: String, CaseIterable, Identifiable, Hashable {
    case today, upcoming, anytime, stalled, review, logbook

    var id: String { rawValue }

    var title: String {
        switch self {
        case .today: "Today"
        case .upcoming: "Upcoming"
        case .anytime: "Anytime"
        case .stalled: "Stalled"
        case .review: "Weekly Review"
        case .logbook: "Logbook"
        }
    }

    var symbolName: String {
        switch self {
        case .today: "star.fill"
        case .upcoming: "calendar"
        case .anytime: "tray.full.fill"
        case .stalled: "hourglass"
        case .review: "checklist"
        case .logbook: "checkmark.circle.fill"
        }
    }

    /// Each list gets its own, so the sidebar is read by colour before it is
    /// read by word. Six greys in a column is a legend, not a sidebar.
    var colorHex: String {
        switch self {
        case .today: "#FF9F0A"
        case .upcoming: "#0A84FF"
        case .anytime: "#5E5CE6"
        case .stalled: "#FF453A"
        case .review: "#30B0C7"
        case .logbook: "#30D158"
        }
    }
}

/// How long a task can sit with nothing happening before it counts as stalled.
///
/// Undated work does not fall out of any other list — Anytime holds everything
/// open, so the one thing you have been quietly avoiding looks exactly like the
/// forty things you simply have not got to yet. This is the list that asks the
/// question nobody volunteers to answer.
enum StalledList {
    static let quietDays = 14
}

enum SidebarSelection: Hashable {
    case smart(SmartList)
    case project(String)
    case tag(String)

    /// Stable key for remembering how this list is grouped and sorted.
    var storageKey: String {
        switch self {
        case .smart(let list): "smart.\(list.rawValue)"
        case .project(let id): "project.\(id)"
        case .tag(let id): "tag.\(id)"
        }
    }

    /// The inverse, for the one thing that has to survive a relaunch as a
    /// selection rather than as a set of view options: what the menu bar is
    /// pointed at. Returns nil for a key that no longer names anything.
    init?(storageKey key: String) {
        let parts = key.split(separator: ".", maxSplits: 1).map(String.init)
        guard parts.count == 2, !parts[1].isEmpty else { return nil }
        switch parts[0] {
        case "smart":
            guard let list = SmartList(rawValue: parts[1]) else { return nil }
            self = .smart(list)
        case "project": self = .project(parts[1])
        case "tag": self = .tag(parts[1])
        default: return nil
        }
    }
}

/// What the menu bar popover is looking at.
///
/// `.agenda` is today, in time order: what has run out, then what is left. It
/// went on into tomorrow and the fortnight after while still being called Today,
/// and nobody looking for the days ahead thought to look there. Those are
/// "Next 7 Days", which is the same agenda carried on for a week. The other scopes
/// are ordinary lists, shown flat, because a project at 320pt is something you
/// glance down rather than navigate.
enum MenuBarScope: Hashable {
    case agenda
    case list(SidebarSelection)

    /// How many days past today the agenda covers here, or nil where what is
    /// shown is a list and not a schedule.
    var agendaDays: Int? {
        switch self {
        case .agenda: 0
        case .list(.smart(.upcoming)): TodoQuery.glanceDays
        case .list: nil
        }
    }

    /// Round-trips through `UserDefaults`. The agenda is the default, so an
    /// unreadable or stale key falls back to it rather than to nothing.
    var storageKey: String {
        switch self {
        case .agenda: "agenda"
        case .list(let selection): selection.storageKey
        }
    }

    init(storageKey key: String) {
        self = SidebarSelection(storageKey: key).map(MenuBarScope.list) ?? .agenda
    }

    /// Whether what this points at still exists. A project or tag can be
    /// deleted while the menu bar is aimed at it, and a popover showing an
    /// empty list under a dead name is a worse answer than the agenda.
    func stillExists(projectIDs: Set<String>, tagIDs: Set<String>) -> Bool {
        switch self {
        case .agenda, .list(.smart): true
        case .list(.project(let id)): projectIDs.contains(id)
        case .list(.tag(let id)): tagIDs.contains(id)
        }
    }
}

// MARK: - Grouping & sorting

enum TodoGrouping: String, CaseIterable, Identifiable, Hashable {
    case none, day, project, tag, dueDate

    var id: String { rawValue }

    var title: String {
        switch self {
        case .none: "No Grouping"
        case .day: "Day"
        case .project: "Project"
        case .tag: "Tag"
        case .dueDate: "Due Date"
        }
    }
}

enum TodoSort: String, CaseIterable, Identifiable, Hashable {
    case manual, dueDate, priority, created

    var id: String { rawValue }

    var title: String {
        switch self {
        case .manual: "Manual"
        case .dueDate: "Due Date"
        case .priority: "Priority"
        case .created: "Date Added"
        }
    }
}

// MARK: - Query

/// Everything needed to turn a sidebar selection into a SQL query. Held by
/// `TodoListModel`; a change restarts the underlying database observation.
struct TodoQuery: Hashable {
    var selection: SidebarSelection = .smart(.today)
    var grouping: TodoGrouping = .none
    var sort: TodoSort = .manual
    var searchText: String = ""
    var showsCompleted: Bool = false

    /// Whether Today and Upcoming also hold work carried over from earlier days.
    ///
    /// Only those two read it: everywhere else a date is a date. Mirrored from
    /// `Preferences.showsOverdue` by `AppModel` rather than read from there
    /// directly, because the list observation restarts off a change to this
    /// struct and nothing else.
    ///
    /// Note this is narrower than the menu bar's reading of the same flag,
    /// which also puts away a block that ran out earlier today. A list of
    /// today's work that dropped this morning's 10:00 the moment it turned
    /// 10:30 would be hiding today, which is the one thing the toggle is for
    /// keeping.
    var showsOverdue: Bool = true

    /// Upcoming is a schedule, so it reads best broken down by day — the same
    /// shape Apple Reminders uses. Picking any grouping explicitly overrides it.
    var resolvedGrouping: TodoGrouping {
        if grouping == .none, case .smart(.upcoming) = selection { return .day }
        return grouping
    }

    /// Whether carried-over work is something this list has an opinion about.
    var canHoldOverdue: Bool {
        selection == .smart(.today) || selection == .smart(.upcoming)
    }

    /// How many days after today `.upcoming` goes on for. Nil is all of them.
    ///
    /// Only the small places ask for fewer, and they say so in their title:
    /// two lists of one name with different numbers on them look like a fault.
    var days: Int?

    /// As far as the menu bar and a phone's widget look ahead, and as far as
    /// days are given a heading each.
    static let glanceDays = 7

    /// What `.upcoming` is called where it stops after `glanceDays`.
    static let glanceTitle = "Next \(glanceDays) Days"

    /// Completed items older than this drop out of the Logbook.
    static let logbookHorizonDays = 30
}

// MARK: - Section

struct TodoSection: Identifiable, Hashable {
    var id: String
    var title: String
    var symbolName: String?
    var colorHex: String?
    var items: [TodoDetail]
    /// Chronological order for day sections; unused by the other groupings.
    var sortKey: Double = 0
    /// The day this section stands for, so adding a task inside it can set the
    /// date without the user typing one.
    var date: Date?
    /// Empty day sections are still shown, so there is somewhere to add to.
    var acceptsQuickAdd: Bool = false
}

/// What a newly captured task inherits from the list it was typed into.
///
/// A list is a claim about a set of tasks, so adding to one should produce a
/// task that belongs to it — otherwise the thing you just typed is not where
/// you typed it. There are two lists on screen at once (the window's and the
/// menu bar's), so the context has to travel with the capture rather than be
/// read off whichever one `AppModel.query` happens to hold.
struct CaptureContext: Equatable {
    var projectID: String?
    var tagNames: [String] = []
    var dueAt: Date?
}
