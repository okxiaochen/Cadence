import Foundation
import GRDB

/// The read-only views: `agenda`, `free`, `report`.
enum ViewCommands {

    // MARK: - agenda

    static var agenda: CommandSpec {
        CommandSpec(
            path: ["agenda"],
            summary: "What is scheduled, in time order.",
            discussion: """
                The same grouping the menu bar shows: anything that has run out \
                of time leads the list in its own Overdue section, then today, \
                tomorrow, and the days after.

                Within a day, work with no time of day is ordered by the manual \
                order the list is arranged in — not by title, which reads as \
                arbitrary from outside and puts a new task wherever its first \
                character happens to fall.
                """,
            arguments: [
                .option("from", "when", "The first day. Defaults to today."),
                .option("days", "n", "How many days to cover.", default: "14"),
                .flag("no-overdue", "Leave out work carried over from earlier days."),
                .flag("all", "Include finished work.")
            ],
            examples: ["cadence agenda", "cadence agenda --days 3 --json"],
            run: { arguments, context in
                let start = try arguments.day("from", context)
                    ?? context.calendar.startOfDay(for: context.now)
                let days = max(1, try arguments.int("days") ?? AgendaBuilder.upcomingDays)
                guard let end = context.calendar.date(byAdding: .day, value: days, to: start) else {
                    throw CLIError.failure("Could not work out that range.", hint: nil)
                }
                // Overdue work sits before the window, so look back far enough
                // to find it — the same reason the menu bar's agenda does.
                let lookback = context.calendar.date(byAdding: .day, value: -365, to: start) ?? start
                let range = DateInterval(
                    start: arguments.flag("no-overdue") ? start : lookback,
                    end: end
                )

                let sections = try context.read { db -> [AgendaSection] in
                    let blocks = try TodoRepository.scheduledBlocks(
                        db, in: range, openOnly: !arguments.flag("all")
                    )
                    let allDay = try TodoRepository.allDay(db, in: range)
                    return AgendaBuilder.sections(
                        blocks: blocks, allDay: allDay, now: context.now, calendar: context.calendar
                    )
                }

                let visible = arguments.flag("no-overdue")
                    ? sections.filter { $0.kind != .overdue }
                    : sections
                let total = visible.reduce(0) { $0 + $1.items.count }
                let meetings = context.meetings?(DateInterval(start: start, end: end)) ?? []
                guard total > 0 || !meetings.isEmpty else { return Render.nothing("items") }

                var lines: [String] = []
                for section in visible {
                    if !lines.isEmpty { lines.append("") }
                    lines.append("\(section.title)  (\(section.items.count))")
                    lines.append(contentsOf: section.items.map { "  " + item($0, context) })
                }
                if !meetings.isEmpty {
                    if !lines.isEmpty { lines.append("") }
                    lines.append("Busy with something else  (\(meetings.count))")
                    lines.append(contentsOf: meetings.map {
                        "  " + Render.dayStamp($0.start, now: context.now, calendar: context.calendar) + "  "
                            + Render.clock($0.start, context.calendar) + "–" + Render.clock($0.end, context.calendar)
                    })
                }

                // Said only where it is known, so that a Mac's silence is not
                // read as a day without meetings.
                let busy: [(String, JSONValue)] = context.meetings == nil ? [] : [
                    ("busy", .array(meetings.map {
                        .object([("startAt", .string(ISO.string($0.start))), ("endAt", .string(ISO.string($0.end)))])
                    }))
                ]
                return CLIResult(
                    json: .object([
                        ("count", .int(total)),
                        ("sections", .array(visible.map { section in
                            .object([
                                ("kind", .string(section.kind.rawValue)),
                                ("title", .string(section.title)),
                                ("count", .int(section.items.count)),
                                ("items", .array(section.items.map { itemJSON($0, context) }))
                            ])
                        }))
                    ] + busy),
                    text: lines.joined(separator: "\n")
                )
            }
        )
    }

    private static func item(_ item: AgendaItem, _ context: CLIContext) -> String {
        var parts = [Resolve.short(item.todo.id), Render.statusMark(item.todo)]
        if let interval = item.interval {
            parts.append(Render.clock(interval.start, context.calendar)
                + "–" + Render.clock(interval.end, context.calendar))
        } else {
            parts.append("all day")
        }
        parts.append(item.todo.title)

        var trailing: [String] = []
        let late = item.daysLate(context.now, calendar: context.calendar)
        if late > 0 { trailing.append("\(late)d late") }
        else if item.isOverdue(context.now, calendar: context.calendar) { trailing.append("overdue") }
        else if item.isUnderway(context.now) { trailing.append("now") }
        if let project = item.project { trailing.append("@\(project.name)") }
        if !trailing.isEmpty { parts.append("(" + trailing.joined(separator: ", ") + ")") }
        return parts.joined(separator: "  ")
    }

    private static func itemJSON(_ item: AgendaItem, _ context: CLIContext) -> JSONValue {
        var pairs: [(String, JSONValue)] = []
        pairs.append(("id", .string(Resolve.short(item.todo.id))))
        pairs.append(("fullId", .string(item.todo.id)))
        pairs.append(("title", .string(item.todo.title)))
        pairs.append(("status", .string(item.todo.status.rawValue)))
        pairs.append(("day", .string(ISO.string(item.day))))
        pairs.append(("startAt", .of(item.interval?.start)))
        pairs.append(("endAt", .of(item.interval?.end)))
        pairs.append(("isAllDay", .bool(item.isAllDay)))
        pairs.append(("isOverdue", .bool(item.isOverdue(context.now, calendar: context.calendar))))
        pairs.append(("daysLate", .int(item.daysLate(context.now, calendar: context.calendar))))
        pairs.append(("isUnderway", .bool(item.isUnderway(context.now))))
        pairs.append(("project", item.project.map(Render.project) ?? .null))
        pairs.append(("url", .string("cadence://show?id=\(item.todo.id)")))
        return .object(pairs)
    }

    // MARK: - free

    static var free: CommandSpec {
        CommandSpec(
            path: ["free"],
            summary: "Find slots long enough for a piece of work.",
            discussion: """
                All of this is deterministic arithmetic over the time blocks \
                already in the database: no model is asked when you are free, \
                and the candidates come back scored and ready to choose \
                between.

                The whole range is searched unless you narrow it. There is no \
                notion of working hours here — say the hours you mean with \
                --not-before and --not-after, which apply to every day \
                searched rather than only the first.

                One limit worth knowing: on a Mac, busy time means Cadence's \
                own blocks and running sessions. Events in Calendar.app are not \
                counted, because reading them needs a permission granted to an \
                application rather than to a command. The app's own calendar \
                view does count them, and so does a server that a Mac has \
                chosen to tell about its calendars.
                """,
            arguments: [
                .option("minutes", "duration", "How long a slot you need.", required: true),
                .option("from", "when", "Earliest. Defaults to now."),
                .option("to", "when", "Latest. Defaults to a week out."),
                .option("not-before", "time", "Never start a slot before this time of day, e.g. 9am."),
                .option("not-after", "time", "Never end a slot after this time of day, e.g. 18:00."),
                .option("buffer", "n", "Minutes of breathing room around existing work.", default: "0"),
                .option("limit", "n", "How many candidates to return.", default: "8")
            ],
            examples: [
                "cadence free --minutes 90m",
                "cadence free --minutes 45m --to friday --not-before 9am --not-after 6pm",
                "cadence free --minutes 30m --buffer 10 --json"
            ],
            run: runFree
        )
    }

    private static func runFree(_ arguments: Invocation, _ context: CLIContext) throws -> CLIResult {
        guard let minutes = try arguments.minutes("minutes") else {
            throw CLIError.usage("--minutes is required.", hint: nil)
        }
        let from: Date = try arguments.moment("from", context)?.date ?? context.now
        let fallbackEnd = context.calendar.date(byAdding: .day, value: 7, to: from)
            ?? from.addingTimeInterval(7 * 86_400)
        let to: Date = try arguments.moment("to", context)?.date ?? fallbackEnd
        guard to > from else {
            throw CLIError.usage("--to has to come after --from.", hint: nil)
        }

        let range = DateInterval(start: from, end: to)
        let busy: [DateInterval] = try context.read { db in
            let blocks: [DateInterval] = try TodoRepository.scheduledBlocks(db, in: range)
                .filter { !$0.block.isAllDay }
                .map(\.interval)
            let sessions: [DateInterval] = try ProgressRepository.running(db)
                .compactMap { $0.interval(now: context.now) }
            return blocks + sessions
        } + (context.meetings?(range) ?? [])

        var constraints = SlotConstraints(durationMinutes: minutes, range: range)
        constraints.bufferMinutes = try arguments.int("buffer") ?? 0
        constraints.notBefore = try arguments.timeOfDay("not-before")
        constraints.notAfter = try arguments.timeOfDay("not-after")
        constraints.granularityMinutes = max(5, context.planning.snapMinutes)
        constraints.limit = max(1, try arguments.int("limit") ?? 8)

        if let floor = constraints.notBefore, let ceiling = constraints.notAfter,
           ceiling.minutesFromMidnight <= floor.minutesFromMidnight {
            throw CLIError.usage(
                "--not-after has to come later in the day than --not-before.",
                hint: nil
            )
        }

        let candidates = SlotFinder.find(
            constraints: constraints,
            busy: busy,
            calendar: context.calendar
        )

        guard !candidates.isEmpty else {
            return CLIResult(
                json: .object([("count", .int(0)), ("slots", .array([]))]),
                text: "No slot of \(Render.duration(minutes)) in that range."
            )
        }

        let slots: [JSONValue] = candidates.map { slot in
            var pairs: [(String, JSONValue)] = []
            pairs.append(("startAt", .string(ISO.string(slot.start))))
            pairs.append(("endAt", .string(ISO.string(slot.end))))
            pairs.append(("score", .double(slot.score)))
            pairs.append(("reasons", .array(slot.reasons.map { .string($0) })))
            return .object(pairs)
        }
        let lines: [String] = candidates.map { slot in
            let day = Render.dayStamp(slot.start, now: context.now, calendar: context.calendar)
            let span = Render.clock(slot.start, context.calendar)
                + "–" + Render.clock(slot.end, context.calendar)
            let why = slot.reasons.isEmpty ? "" : "  (" + slot.reasons.joined(separator: ", ") + ")"
            return day + "  " + span + why
        }

        return CLIResult(
            json: .object([
                ("count", .int(candidates.count)),
                ("durationMinutes", .int(minutes)),
                ("slots", .array(slots))
            ]),
            text: lines.joined(separator: "\n")
        )
    }

    // MARK: - report

    static var report: CommandSpec {
        CommandSpec(
            path: ["report"],
            summary: "Where recorded time went.",
            discussion: "Counts sessions — time actually spent — not time blocks, which are the plan.",
            arguments: [
                .option("from", "when", "Start of the period. Defaults to the start of today."),
                .option("to", "when", "End of the period. Defaults to now."),
                .option("days", "n", "Shorthand for the last n days, ending now.")
            ],
            examples: ["cadence report", "cadence report --days 7 --json"],
            run: { arguments, context in
                let end = try arguments.moment("to", context)?.date ?? context.now
                var start = try arguments.moment("from", context)?.date
                if start == nil, let days = try arguments.int("days") {
                    start = context.calendar.date(
                        byAdding: .day,
                        value: -max(1, days),
                        to: context.calendar.startOfDay(for: end)
                    )
                }
                let range = DateInterval(
                    start: start ?? context.calendar.startOfDay(for: end),
                    end: max(end, start ?? end)
                )

                let report = try context.read { db in try ProgressRepository.report(db, in: range) }
                let byProject = report.byProject()

                guard report.totalMinutes > 0 || !report.notes.isEmpty else {
                    return CLIResult(
                        json: .object([
                            ("from", .string(ISO.string(range.start))),
                            ("to", .string(ISO.string(range.end))),
                            ("totalMinutes", .int(0)),
                            ("byProject", .array([])),
                            ("sessions", .array([]))
                        ]),
                        text: "No time recorded in that period."
                    )
                }

                var lines = [
                    "\(Render.duration(report.totalMinutes)) across "
                        + "\(report.sessions.count) session(s)"
                ]
                if !byProject.isEmpty {
                    lines.append("")
                    lines.append(contentsOf: byProject.map {
                        "  " + Render.duration($0.minutes).padding(
                            toLength: 8, withPad: " ", startingAt: 0
                        ) + ($0.project?.name ?? "No project")
                    })
                }

                return CLIResult(
                    json: .object([
                        ("from", .string(ISO.string(range.start))),
                        ("to", .string(ISO.string(range.end))),
                        ("totalMinutes", .int(report.totalMinutes)),
                        ("sessionCount", .int(report.sessions.count)),
                        ("byProject", .array(byProject.map { project, minutes in
                            .object([
                                ("project", project.map(Render.project) ?? .null),
                                ("minutes", .int(minutes))
                            ])
                        })),
                        ("sessions", .array(report.sessions.map { line in
                            .object([
                                ("taskId", .string(Resolve.short(line.todo.id))),
                                ("title", .string(line.todo.title)),
                                ("project", line.project.map(Render.project) ?? .null),
                                ("startedAt", .string(ISO.string(line.entry.startedAt))),
                                ("endedAt", .of(line.entry.endedAt)),
                                ("minutes", .int(line.minutes))
                            ])
                        })),
                        ("notes", .array(report.notes.map { line in
                            .object([
                                ("taskId", .string(Resolve.short(line.todo.id))),
                                ("title", .string(line.todo.title)),
                                ("note", .string(line.entry.note)),
                                ("at", .string(ISO.string(line.entry.startedAt)))
                            ])
                        }))
                    ]),
                    text: lines.joined(separator: "\n")
                )
            }
        )
    }
}
