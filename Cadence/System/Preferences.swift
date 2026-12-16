import Foundation
import Observation

/// User settings, backed by `UserDefaults`. Small enough that a hand-rolled
/// observable beats a property-wrapper framework, and it gives the AI layer a
/// single place to read planning constraints from in M3.
@MainActor
@Observable
final class Preferences {
    static let shared = Preferences()

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        workdayStartHour = defaults.integer(forKey: Key.workdayStart, default: 9)
        workdayEndHour = defaults.integer(forKey: Key.workdayEnd, default: 18)
        includesWeekends = defaults.bool(forKey: Key.includesWeekends, default: false)
        defaultEstimateMinutes = defaults.integer(forKey: Key.defaultEstimate, default: 30)
        allowsConcurrentTimers = defaults.bool(forKey: Key.concurrentTimers, default: true)
        snapMinutes = defaults.integer(forKey: Key.snapMinutes, default: 15)
        storedHourHeight = min(200, max(24, defaults.double(forKey: Key.hourHeight, default: 48)))
        hiddenCalendarIDs = Set(defaults.stringArray(forKey: Key.hiddenCalendars) ?? [])
        showsOverdue = defaults.bool(forKey: Key.showsOverdue, default: true)
        menuBarScope = MenuBarScope(
            storageKey: defaults.string(forKey: Key.menuBarScope) ?? ""
        )
        meegleEnabled = defaults.bool(forKey: Key.meegle, default: false)
        personaID = defaults.string(forKey: Key.personaID) ?? Persona.fallback.id
        customPersonas = .decodedPersonas(from: defaults.data(forKey: Key.customPersonas))
        place = defaults.string(forKey: Key.place) ?? ""
        backgroundStyle = BackgroundStyle(
            rawValue: defaults.string(forKey: Key.backgroundStyle) ?? ""
        ) ?? .solid
        backgroundOpacity = defaults.double(forKey: Key.backgroundOpacity, default: 0.7)
        appAppearance = AppAppearance(
            rawValue: defaults.string(forKey: Key.appearance) ?? ""
        ) ?? .system
    }

    // MARK: - Planning

    var workdayStartHour: Int { didSet { defaults.set(workdayStartHour, forKey: Key.workdayStart) } }
    var workdayEndHour: Int { didSet { defaults.set(workdayEndHour, forKey: Key.workdayEnd) } }
    var includesWeekends: Bool { didSet { defaults.set(includesWeekends, forKey: Key.includesWeekends) } }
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
    /// can be an hour's drive apart.
    var place: String { didSet { defaults.set(place, forKey: Key.place) } }

    /// Which character the companion is, by `Persona.id`.
    ///
    /// The id is stored rather than the persona itself so that improving a
    /// shipped voice reaches everybody on it. A copy is what you get when you
    /// want to be left alone — see `Persona.copyForEditing`.
    var personaID: String { didSet { defaults.set(personaID, forKey: Key.personaID) } }

    /// Characters somebody wrote or copied. Built-ins are code and are never in
    /// here, so a custom one can never shadow a built-in id by accident.
    var customPersonas: [Persona] {
        didSet { defaults.set(customPersonas.encoded, forKey: Key.customPersonas) }
    }

    /// Every character available to choose between, shipped ones first.
    var allPersonas: [Persona] { Persona.builtIns + customPersonas }

    /// The one in force. Falls back rather than failing: a persona deleted
    /// while selected should leave a companion with a voice, not a mute one.
    var persona: Persona {
        customPersonas.first { $0.id == personaID }
            ?? Persona.builtIns.first { $0.id == personaID }
            ?? Persona.fallback
    }

    // MARK: - Connectors

    /// Whether the AI may read the user's Meegle (Lark Project) work items.
    ///
    /// Off by default. It reaches outside the app to a work account, which is a
    /// decision the user makes deliberately rather than discovers — the same
    /// reasoning as `ExternalAgentService`. While it is off the tools are not
    /// merely refused, they are absent from the catalog.
    var meegleEnabled: Bool { didSet { defaults.set(meegleEnabled, forKey: Key.meegle) } }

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
            appAppearance.apply()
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

    /// The working-hours window for a given day, or nil on a non-working day.
    func workingHours(on day: Date, calendar: Calendar = .current) -> DateInterval? {
        let weekday = calendar.component(.weekday, from: day)
        let isWeekend = weekday == 1 || weekday == 7
        if isWeekend && !includesWeekends { return nil }

        let start = calendar.startOfDay(for: day)
        guard let from = calendar.date(byAdding: .hour, value: workdayStartHour, to: start),
              let to = calendar.date(byAdding: .hour, value: workdayEndHour, to: start),
              to > from
        else { return nil }
        return DateInterval(start: from, end: to)
    }

    private enum Key {
        static let workdayStart = "workdayStartHour"
        static let workdayEnd = "workdayEndHour"
        static let includesWeekends = "includesWeekends"
        static let defaultEstimate = "defaultEstimateMinutes"
        static let concurrentTimers = "allowsConcurrentTimers"
        static let snapMinutes = "snapMinutes"
        static let hourHeight = "hourHeight"
        static let hiddenCalendars = "hiddenCalendarIDs"
        // The key the menu bar's own `@AppStorage` used, so anyone who has
        // already collapsed the section keeps it collapsed.
        static let showsOverdue = "menuBarShowsOverdue"
        static let menuBarScope = "menuBarScope"
        static let meegle = "meegleEnabled"
        static let personaID = "personaID"
        static let customPersonas = "customPersonas"
        static let backgroundStyle = "backgroundStyle"
        static let backgroundOpacity = "backgroundOpacity"
        static let appearance = "appAppearance"
        static let viewOptions = "listViewOptions"
        static let place = "place"
    }
}

private extension UserDefaults {
    func integer(forKey key: String, default fallback: Int) -> Int {
        object(forKey: key) == nil ? fallback : integer(forKey: key)
    }

    func double(forKey key: String, default fallback: Double) -> Double {
        object(forKey: key) == nil ? fallback : double(forKey: key)
    }

    func bool(forKey key: String, default fallback: Bool) -> Bool {
        object(forKey: key) == nil ? fallback : bool(forKey: key)
    }
}
