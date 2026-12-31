import Foundation

/// The planning settings — the ones that change what the app does with your
/// time, as against how a window looks.
///
/// This exists as a value type separate from `Preferences` because two
/// processes need it. `Preferences` is `@MainActor @Observable` and lives
/// alongside appearance settings that pull in SwiftUI, none of which a command
/// line tool can or should carry; but the `cadence` command has to read the
/// same keys the app writes. A second copy of those key strings is a bug
/// waiting for the day somebody renames one.
///
/// There used to be working hours here — a start hour, an end hour, and whether
/// weekends counted. They went in 0.14.0 because almost nobody ever changed
/// them and they bought less than they cost: three settings to maintain so that
/// one command could default to a window the caller can simply state. What
/// replaced them is `cadence free --not-before 9am --not-after 6pm`, which says
/// the same thing at the moment it matters and does not have to be kept in
/// sync with anybody's actual week.
struct PlanningPreferences: Equatable {

    /// The app's `UserDefaults` domain.
    ///
    /// A command line tool's `UserDefaults.standard` is its *own* domain, keyed
    /// on the executable name, so reading settings there would quietly return
    /// defaults for everything rather than what the user has set.
    static let suiteName = "dev.xiaochen.Cadence"

    enum Key {
        static let defaultEstimate = "defaultEstimateMinutes"
        static let concurrentTimers = "allowsConcurrentTimers"
        static let snapMinutes = "snapMinutes"
        /// Named for the menu bar because that is where the toggle started, and
        /// anyone who has already collapsed that section keeps it collapsed.
        static let showsOverdue = "menuBarShowsOverdue"
    }

    var defaultEstimateMinutes = 30
    var allowsConcurrentTimers = true
    var snapMinutes = 15
    var showsOverdue = true

    init() {}

    init(_ defaults: UserDefaults) {
        defaultEstimateMinutes = defaults.planningInt(Key.defaultEstimate, 30)
        allowsConcurrentTimers = defaults.planningBool(Key.concurrentTimers, true)
        snapMinutes = defaults.planningInt(Key.snapMinutes, 15)
        showsOverdue = defaults.planningBool(Key.showsOverdue, true)
    }
}

extension UserDefaults {
    /// The app's own settings. On a Mac those are the app's `standard`; a
    /// server has no bundle to have any, so `cadence serve` keeps them where
    /// `cadence config` looks.
    static var forCadence: UserDefaults {
        #if os(macOS)
        .standard
        #else
        serverDefaults
        #endif
    }

    #if !os(macOS)
    private static let serverDefaults: UserDefaults = {
        let override = ProcessInfo.processInfo.environment["CADENCE_DEFAULTS_SUITE"] ?? ""
        return UserDefaults(suiteName: override.isEmpty ? PlanningPreferences.suiteName : override) ?? .standard
    }()
    #endif

    func planningInt(_ key: String, _ fallback: Int) -> Int {
        object(forKey: key) == nil ? fallback : integer(forKey: key)
    }

    func planningDouble(_ key: String, _ fallback: Double) -> Double {
        object(forKey: key) == nil ? fallback : double(forKey: key)
    }

    func planningBool(_ key: String, _ fallback: Bool) -> Bool {
        object(forKey: key) == nil ? fallback : bool(forKey: key)
    }
}
