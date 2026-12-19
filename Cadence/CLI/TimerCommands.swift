import Foundation
import GRDB

/// `cadence timer …`
enum TimerCommands {

    static var spec: CommandSpec {
        CommandSpec(
            path: ["timer"],
            summary: "Start and stop timing work.",
            discussion: """
                Timing a task deliberately does not change its status. \
                Promoting it to "doing" reads well until you notice nothing \
                ever puts it back, and Today matches on that status — so every \
                task ever timed would move into Today and stay there.

                Several tasks can be timed at once unless the app's "one timer \
                at a time" setting is on, but never two on the same task. A \
                session shorter than a minute is discarded on stop rather than \
                recorded: an accidental start should leave no trace.
                """,
            children: [start, stop, stopAll, status]
        )
    }

    static var start: CommandSpec {
        CommandSpec(
            path: ["timer", "start"],
            summary: "Start timing a task.",
            arguments: [
                .positional("id", "Task id or prefix."),
                .option("at", "when", "Backdate the start."),
                .flag("exclusive", "Stop every other running timer first.")
            ],
            examples: ["cadence timer start 9f2a1c3d", "cadence timer start 9f2a1c3d --at -25m"],
            run: { arguments, context in
                let at = try arguments.moment("at", context)?.date ?? context.now
                guard at <= context.now else {
                    throw CLIError.usage("A timer cannot start in the future.", hint: nil)
                }
                let exclusive = arguments.flag("exclusive") || !context.planning.allowsConcurrentTimers

                let (entry, detail, stopped) = try context.write { db -> (ProgressEntry, TodoDetail, [ProgressEntry]) in
                    let todo = try Resolve.task(db, arguments.positional(0) ?? "")
                    var stopped: [ProgressEntry] = []
                    if exclusive {
                        stopped = try ProgressRepository.stopAll(db, at: at)
                            .filter { $0.taskID != todo.id }
                    }
                    let entry = try ProgressRepository.startSession(db, taskID: todo.id, at: at)
                    guard let detail = try TodoRepository.fetchDetail(db, id: todo.id) else {
                        throw CLIError.failure("Task vanished.", hint: nil)
                    }
                    return (entry, detail, stopped)
                }

                var lines = ["Timing  " + Render.line(detail, now: context.now, calendar: context.calendar)]
                if !stopped.isEmpty {
                    lines.append("Stopped \(stopped.count) other timer(s).")
                }
                return CLIResult(
                    json: .object([
                        ("ok", .bool(true)),
                        ("entry", Render.entry(entry, now: context.now)),
                        ("task", Render.task(detail, now: context.now, calendar: context.calendar)),
                        ("stoppedOthers", .int(stopped.count))
                    ]),
                    text: lines.joined(separator: "\n")
                )
            }
        )
    }

    static var stop: CommandSpec {
        CommandSpec(
            path: ["timer", "stop"],
            summary: "Stop the timer on a task.",
            discussion: """
                With no id, stops the one timer that is running. If several are, \
                it says so rather than guessing — use `timer stop-all`, or name \
                the one you mean.
                """,
            arguments: [
                .positional("id", "Task id or prefix.", required: false),
                .option("at", "when", "Backdate the stop."),
                .option("note", "text", "Record what the session got to.")
            ],
            examples: [
                "cadence timer stop",
                #"cadence timer stop 9f2a1c3d --note "got the parser working""#
            ],
            run: { arguments, context in
                let at = try arguments.moment("at", context)?.date ?? context.now
                let note = arguments.string("note") ?? ""

                let (entry, detail) = try context.write { db -> (ProgressEntry?, TodoDetail) in
                    let taskID: String
                    if let given = arguments.positional(0) {
                        taskID = try Resolve.task(db, given).id
                    } else {
                        let running = try ProgressRepository.running(db)
                        switch running.count {
                        case 1: taskID = running[0].taskID
                        case 0:
                            throw CLIError.failure("No timer is running.", hint: nil)
                        default:
                            let names = try TodoRepository.fetch(db, ids: running.map(\.taskID))
                                .map { "  \(Resolve.short($0.id))  \($0.title)" }
                                .joined(separator: "\n")
                            throw CLIError.failure(
                                "\(running.count) timers are running.",
                                hint: "Name one, or use `cadence timer stop-all`:\n" + names
                            )
                        }
                    }
                    guard try ProgressRepository.running(db, taskID: taskID) != nil else {
                        throw CLIError.failure(
                            "No timer is running on \(Resolve.short(taskID)).",
                            hint: "`cadence timer status` lists what is."
                        )
                    }
                    let entry = try ProgressRepository.stopSession(db, taskID: taskID, at: at, note: note)
                    guard let detail = try TodoRepository.fetchDetail(db, id: taskID) else {
                        throw CLIError.failure("Task vanished.", hint: nil)
                    }
                    return (entry, detail)
                }

                // Under a minute is thrown away rather than written, so say so
                // instead of reporting a success with nothing behind it.
                guard let entry else {
                    return CLIResult(
                        json: .object([
                            ("ok", .bool(true)),
                            ("recorded", .bool(false)),
                            ("message", .string("Shorter than a minute — nothing recorded.")),
                            ("task", Render.task(detail, now: context.now, calendar: context.calendar))
                        ]),
                        text: "Stopped. Shorter than a minute, so nothing was recorded."
                    )
                }
                return CLIResult(
                    json: .object([
                        ("ok", .bool(true)),
                        ("recorded", .bool(true)),
                        ("entry", Render.entry(entry, now: context.now)),
                        ("task", Render.task(detail, now: context.now, calendar: context.calendar))
                    ]),
                    text: "Stopped  \(Render.duration(entry.minutes(now: context.now)))  "
                        + Render.line(detail, now: context.now, calendar: context.calendar)
                )
            }
        )
    }

    static var stopAll: CommandSpec {
        CommandSpec(
            path: ["timer", "stop-all"],
            summary: "Stop every running timer.",
            arguments: [.option("at", "when", "Backdate the stop.")],
            examples: ["cadence timer stop-all"],
            run: { arguments, context in
                let at = try arguments.moment("at", context)?.date ?? context.now
                let stopped = try context.write { db in try ProgressRepository.stopAll(db, at: at) }
                guard !stopped.isEmpty else {
                    return CLIResult(
                        json: .object([("ok", .bool(true)), ("count", .int(0))]),
                        text: "No timer was running."
                    )
                }
                return CLIResult(
                    json: .object([
                        ("ok", .bool(true)),
                        ("count", .int(stopped.count)),
                        ("entries", .array(stopped.map { Render.entry($0, now: context.now) }))
                    ]),
                    text: "Stopped \(stopped.count) timer(s), "
                        + Render.duration(stopped.reduce(0) { $0 + $1.minutes(now: context.now) })
                        + " recorded."
                )
            }
        )
    }

    static var status: CommandSpec {
        CommandSpec(
            path: ["timer", "status"],
            summary: "What is being timed right now.",
            examples: ["cadence timer status --json"],
            run: { _, context in
                let running = try context.read { db -> [(ProgressEntry, TodoDetail)] in
                    try ProgressRepository.running(db).compactMap { entry in
                        guard let detail = try TodoRepository.fetchDetail(db, id: entry.taskID) else {
                            return nil
                        }
                        return (entry, detail)
                    }
                }
                guard !running.isEmpty else {
                    return CLIResult(
                        json: .object([("count", .int(0)), ("running", .array([]))]),
                        text: "Nothing is being timed."
                    )
                }
                return CLIResult(
                    json: .object([
                        ("count", .int(running.count)),
                        ("running", .array(running.map { entry, detail in
                            .object([
                                ("entry", Render.entry(entry, now: context.now)),
                                ("task", Render.task(detail, now: context.now, calendar: context.calendar))
                            ])
                        }))
                    ]),
                    text: running.map { entry, detail in
                        Render.duration(entry.minutes(now: context.now)) + "  "
                            + Render.line(detail, now: context.now, calendar: context.calendar)
                    }.joined(separator: "\n")
                )
            }
        )
    }
}
