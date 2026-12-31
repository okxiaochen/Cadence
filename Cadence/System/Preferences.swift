import Foundation
import Observation

/// User settings, backed by `UserDefaults`. Small enough that a hand-rolled
/// observable beats a property-wrapper framework, and it gives the AI layer a
/// single place to read planning constraints from in M3.
@MainActor
@Observable
final class Preferences {
    static let shared = Preferences(defaults: .forCadence)

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        defaultEstimateMinutes = defaults.planningInt(Key.defaultEstimate, 30)
        allowsConcurrentTimers = defaults.planningBool(Key.concurrentTimers, true)
        snapMinutes = defaults.planningInt(Key.snapMinutes, 15)
        storedHourHeight = min(200, max(24, defaults.planningDouble(Key.hourHeight, 48)))
        hiddenCalendarIDs = Set(defaults.stringArray(forKey: Key.hiddenCalendars) ?? [])
        showsOverdue = defaults.planningBool(Key.showsOverdue, true)
        menuBarScope = MenuBarScope(
            storageKey: defaults.string(forKey: Key.menuBarScope) ?? ""
        )
        backgroundStyle = BackgroundStyle(
            rawValue: defaults.string(forKey: Key.backgroundStyle) ?? ""
        ) ?? .solid
        backgroundOpacity = defaults.planningDouble(Key.backgroundOpacity, 0.7)
        appAppearance = AppAppearance(
            rawValue: defaults.string(forKey: Key.appearance) ?? ""
        ) ?? .system
    }

    // MARK: - Planning

    var defaultEstimateMinutes: Int { didSet { defaults.set(defaultEstimateMinutes, forKey: Key.defaultEstimate) } }

    /// Whether several tasks may be timed at once. On by default: work really
    /// does interleave, and a timer that stops your other timer silently loses
    /// the time it refused to record. Switch it off to have starting one task
    /// stop the rest.
    var allowsConcurrentTimers: Bool {
        didSet { defaults.set(allowsConcurrentTimers, forKey: Key.concurrentTimers) }
    }

    // MARK: - Calendar view

    /// Drag and resize snap granularity, in minutes.
    var snapMinutes: Int { didSet { defaults.set(snapMinutes, forKey: Key.snapMinutes) } }

    /// Points per hour in the grid, clamped to a usable zoom range.
    ///
    /// Backed by a separate stored property on purpose: `@Observable` rewrites
    /// stored properties into computed ones, so clamping by re-assigning inside
    /// `didSet` would recurse into the generated setter and overflow the stack.
    var hourHeight: Double {
        get { storedHourHeight }
        set {
            storedHourHeight = min(200, max(24, newValue))
            defaults.set(storedHourHeight, forKey: Key.hourHeight)
        }
    }

    private var storedHourHeight: Double

    /// Where the user is, in their own words: a city, a district, a postcode.
    ///
    /// Needed because the obvious way for a command-line tool to find out —
    /// letting the service geolocate the request — answers with the internet
    /// provider's exchange. That is the right answer to "where did this
    /// connection come from" and the wrong answer to "where am I", and the two

    // MARK: - Overdue work

    /// Whether work that is already late is shown as part of today — in the
    /// Today list, in the menu bar agenda, and in the counts both carry.
    ///
    /// One flag for all of them on purpose. Putting overdue away means "not
    /// now", and it is not "not now" if the same seven tasks are waiting in
    /// the next list along, or if a badge goes on reporting a number you have
    /// just dismissed. The reason for hiding it is to be able to look at today
    /// and see only today, which two of three surfaces cannot deliver.
    var showsOverdue: Bool { didSet { defaults.set(showsOverdue, forKey: Key.showsOverdue) } }

    /// Which list the popover shows. Remembered, because pointing it at a
    /// project is a decision rather than a detour — and a switcher that forgot
    /// would have to be used every time instead of once.
    ///
    /// A project deleted while selected reads back as `.agenda` on the next
    /// launch, since `SidebarSelection(storageKey:)` only resolves shapes and
    /// `AppModel` drops a scope whose project or tag has gone.
    var menuBarScope: MenuBarScope {
        didSet { defaults.set(menuBarScope.storageKey, forKey: Key.menuBarScope) }
    }

    // MARK: - Appearance

    var backgroundStyle: BackgroundStyle {
        didSet { defaults.set(backgroundStyle.rawValue, forKey: Key.backgroundStyle) }
    }

    var backgroundOpacity: Double {
        didSet { defaults.set(backgroundOpacity, forKey: Key.backgroundOpacity) }
    }

    var appAppearance: AppAppearance {
        didSet {
            defaults.set(appAppearance.rawValue, forKey: Key.appearance)
            #if canImport(AppKit)
            appAppearance.apply()
            #endif
        }
    }

    var background: BackgroundAppearance {
        BackgroundAppearance(style: backgroundStyle, opacity: backgroundOpacity)
    }

    /// Calendars the user has switched off in the busy overlay.
    var hiddenCalendarIDs: Set<String> {
        didSet { defaults.set(Array(hiddenCalendarIDs), forKey: Key.hiddenCalendars) }
    }

    // MARK: - Per-list view options

    /// How each list is grouped and sorted, remembered per list.
    ///
    /// Global would be wrong: "group Anytime by project" and "leave Today as a
    /// flat list" are both reasonable at the same time, and having to re-pick
    /// on every switch is why the menu felt like it did nothing.
    func viewOptions(for selection: SidebarSelection) -> (grouping: TodoGrouping, sort: TodoSort)? {
        guard let stored = defaults.dictionary(forKey: Key.viewOptions)?[selection.storageKey]
                as? [String: String] else { return nil }
        guard let grouping = stored["grouping"].flatMap(TodoGrouping.init(rawValue:)),
              let sort = stored["sort"].flatMap(TodoSort.init(rawValue:))
        else { return nil }
        return (grouping, sort)
    }

    func setViewOptions(
        grouping: TodoGrouping,
        sort: TodoSort,
        for selection: SidebarSelection
    ) {
        var all = defaults.dictionary(forKey: Key.viewOptions) as? [String: [String: String]] ?? [:]
        all[selection.storageKey] = ["grouping": grouping.rawValue, "sort": sort.rawValue]
        defaults.set(all, forKey: Key.viewOptions)
    }

    // MARK: - Derived

    /// The planning settings, for anything that has to agree with the
    /// `cadence` command about them.
    var planning: PlanningPreferences {
        var snapshot = PlanningPreferences()
        snapshot.defaultEstimateMinutes = defaultEstimateMinutes
        snapshot.allowsConcurrentTimers = allowsConcurrentTimers
        snapshot.snapMinutes = snapMinutes
        snapshot.showsOverdue = showsOverdue
        return snapshot
    }

    private enum Key {
        // The planning keys are defined once, in `PlanningPreferences`, because
        // the `cadence` command reads and writes the same ones.
        static let defaultEstimate = PlanningPreferences.Key.defaultEstimate
        static let concurrentTimers = PlanningPreferences.Key.concurrentTimers
        static let snapMinutes = PlanningPreferences.Key.snapMinutes
        static let showsOverdue = PlanningPreferences.Key.showsOverdue
        static let hourHeight = "hourHeight"
        static let hiddenCalendars = "hiddenCalendarIDs"
        static let menuBarScope = "menuBarScope"
        static let backgroundStyle = "backgroundStyle"
        static let backgroundOpacity = "backgroundOpacity"
        static let appearance = "appAppearance"
        static let viewOptions = "listViewOptions"
    }
}
