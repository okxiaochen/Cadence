import Foundation

/// `cadence config …`
///
/// Only the planning settings — the ones that change what the app *does* with
/// your time. Window size, translucency and appearance are deliberately absent:
/// they are decisions about a window, and an agent has no business making them.
enum ConfigCommands {

    private struct Setting {
        var key: String
        var summary: String
        var kind: Kind

        enum Kind {
            case int(min: Int, max: Int)
            case bool
        }
    }

    private static let settings: [Setting] = [
        Setting(key: PlanningPreferences.Key.defaultEstimate,
                summary: "Minutes a new time block gets when nothing says otherwise.",
                kind: .int(min: 5, max: 480)),
        Setting(key: PlanningPreferences.Key.concurrentTimers,
                summary: "Whether several tasks may be timed at once.",
                kind: .bool),
        Setting(key: PlanningPreferences.Key.snapMinutes,
                summary: "Granularity of dragging, and of the slots `cadence free` offers.",
                kind: .int(min: 1, max: 60)),
        Setting(key: PlanningPreferences.Key.showsOverdue,
                summary: "Whether Today and the menu bar carry work from earlier days.",
                kind: .bool)
    ]

    static var spec: CommandSpec {
        CommandSpec(
            path: ["config"],
            summary: "Read and change the planning settings.",
            discussion: """
                These are the settings that change what the app does with your \
                time. Appearance and window settings are not here on purpose.

                They are stored where the app keeps them, so a change shows up \
                in Settings and vice versa. The app reads them at launch, so a \
                change made here reaches a running copy the next time it starts.
                """,
            children: [get, set, keys]
        )
    }

    static var get: CommandSpec {
        CommandSpec(
            path: ["config", "get"],
            summary: "Print the settings, or one of them.",
            arguments: [
                .positional("key", "A single setting to print.", required: false,
                            choices: settings.map(\.key))
            ],
            examples: ["cadence config get", "cadence config get snapMinutes"],
            run: { arguments, context in
                let planning = context.planning
                let values = current(planning)

                if let key = arguments.positional(0) {
                    guard let value = values.first(where: { $0.0 == key }) else {
                        throw CLIError.usage(
                            "Unknown setting '\(key)'.",
                            hint: "Run `cadence config keys`."
                        )
                    }
                    return CLIResult(
                        json: .object([(value.0, value.1)]),
                        text: plain(value.1)
                    )
                }

                return CLIResult(
                    json: .object(values),
                    text: values.map { key, value in
                        key.padding(toLength: 24, withPad: " ", startingAt: 0) + plain(value)
                    }.joined(separator: "\n")
                )
            }
        )
    }

    static var set: CommandSpec {
        CommandSpec(
            path: ["config", "set"],
            summary: "Change one setting.",
            arguments: [
                .positional("key", "Which setting.", choices: settings.map(\.key)),
                .positional("value", "Its new value.")
            ],
            examples: [
                "cadence config set defaultEstimateMinutes 45",
                "cadence config set menuBarShowsOverdue false"
            ],
            run: { arguments, _ in
                let key = arguments.positional(0) ?? ""
                let raw = arguments.positional(1) ?? ""
                guard let setting = settings.first(where: { $0.key == key }) else {
                    throw CLIError.usage("Unknown setting '\(key)'.", hint: "Run `cadence config keys`.")
                }
                guard let defaults = CLIContext.defaults else {
                    throw CLIError.failure("Could not open the app's settings.", hint: nil)
                }

                let stored: JSONValue
                switch setting.kind {
                case .int(let low, let high):
                    guard let value = Int(raw) else {
                        throw CLIError.usage("\(key) wants a whole number, got '\(raw)'.", hint: nil)
                    }
                    guard (low...high).contains(value) else {
                        throw CLIError.usage("\(key) has to be between \(low) and \(high).", hint: nil)
                    }
                    defaults.set(value, forKey: key)
                    stored = .int(value)
                case .bool:
                    guard let value = boolean(raw) else {
                        throw CLIError.usage(
                            "\(key) wants true or false, got '\(raw)'.",
                            hint: "Accepted: true, false, yes, no, on, off, 1, 0."
                        )
                    }
                    defaults.set(value, forKey: key)
                    stored = .bool(value)
                }
                // Linux writes settings out when asked, not when it gets
                // round to it — which is after this process has gone.
                _ = defaults.synchronize()

                return CLIResult(
                    json: .object([("ok", .bool(true)), (key, stored)]),
                    text: "\(key) = \(plain(stored))"
                )
            }
        )
    }

    static var keys: CommandSpec {
        CommandSpec(
            path: ["config", "keys"],
            summary: "What each setting means.",
            examples: ["cadence config keys --json"],
            run: { _, _ in
                CLIResult(
                    json: .array(settings.map { setting in
                        .object([
                            ("key", .string(setting.key)),
                            ("summary", .string(setting.summary)),
                            ("type", .string({
                                switch setting.kind {
                                case .int: return "integer"
                                case .bool: return "boolean"
                                }
                            }())),
                            ("range", {
                                switch setting.kind {
                                case .int(let low, let high):
                                    return .string("\(low)–\(high)")
                                case .bool:
                                    return .string("true|false")
                                }
                            }())
                        ])
                    }),
                    text: settings.map {
                        $0.key.padding(toLength: 24, withPad: " ", startingAt: 0) + $0.summary
                    }.joined(separator: "\n")
                )
            }
        )
    }

    private static func current(_ planning: PlanningPreferences) -> [(String, JSONValue)] {
        [
            (PlanningPreferences.Key.defaultEstimate, .int(planning.defaultEstimateMinutes)),
            (PlanningPreferences.Key.concurrentTimers, .bool(planning.allowsConcurrentTimers)),
            (PlanningPreferences.Key.snapMinutes, .int(planning.snapMinutes)),
            (PlanningPreferences.Key.showsOverdue, .bool(planning.showsOverdue))
        ]
    }

    private static func plain(_ value: JSONValue) -> String {
        switch value {
        case .string(let text): return text
        default: return value.encoded()
        }
    }

    private static func boolean(_ text: String) -> Bool? {
        switch text.lowercased() {
        case "true", "yes", "on", "1": return true
        case "false", "no", "off", "0": return false
        default: return nil
        }
    }
}
