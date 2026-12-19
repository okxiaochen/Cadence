import Foundation
import GRDB

/// `cadence log …` — the record of what happened, as against `cadence block`,
/// which is the plan for what will.
enum LogCommands {

    static var spec: CommandSpec {
        CommandSpec(
            path: ["log"],
            summary: "Record time spent and notes on where the work got to.",
            discussion: """
                A task has at most one time block but any number of log \
                entries, so "I worked on this in three sittings" belongs here \
                rather than in extra blocks — loosening the one-block rule \
                would take the estimate rule with it.

                A session has a start and an end; a note is a line with no \
                duration.
                """,
            children: [note, time, list, edit, remove]
        )
    }

    static var note: CommandSpec {
        CommandSpec(
            path: ["log", "note"],
            summary: "Add a note to a task's timeline.",
            arguments: [
                .positional("id", "Task id or prefix."),
                .positional("text", "What to record.", repeatable: true),
                .option("at", "when", "When it happened. Defaults to now.")
            ],
            examples: [#"cadence log note 9f2a1c3d "blocked on the signing cert""#],
            run: { arguments, context in
                let text = arguments.positionals.dropFirst().joined(separator: " ")
                guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    throw CLIError.usage("Nothing to record.", hint: arguments.spec.usageLine)
                }
                let at = try arguments.moment("at", context)?.date ?? context.now

                let (entry, todo) = try context.write { db -> (ProgressEntry, Todo) in
                    let todo = try Resolve.task(db, arguments.positional(0) ?? "")
                    guard let entry = try ProgressRepository.addNote(
                        db, taskID: todo.id, text: text, at: at
                    ) else {
                        throw CLIError.usage("Nothing to record.", hint: nil)
                    }
                    return (entry, todo)
                }
                return one(entry, todo, context, verb: "Noted")
            }
        )
    }

    static var time: CommandSpec {
        CommandSpec(
            path: ["log", "time"],
            summary: "Record time already spent, without running a timer.",
            discussion: """
                Give either both ends (--from, --to) or a length (--minutes), \
                which is measured backwards from --ending, or from now.
                """,
            arguments: [
                .positional("id", "Task id or prefix."),
                .option("from", "when", "Start of the session."),
                .option("to", "when", "End of the session."),
                .option("minutes", "duration", "Length, if giving one end or none."),
                .option("ending", "when", "The end the length is measured back from. Defaults to now."),
                .option("note", "text", "What the session got to.")
            ],
            examples: [
                #"cadence log time 9f2a1c3d --from "yesterday 14:00" --to "yesterday 16:00""#,
                "cadence log time 9f2a1c3d --minutes 45m"
            ],
            run: { arguments, context in
                let from = try arguments.moment("from", context)?.date
                let to = try arguments.moment("to", context)?.date
                let minutes = try arguments.minutes("minutes")

                let start: Date
                let end: Date
                switch (from, to, minutes) {
                case let (from?, to?, nil):
                    (start, end) = (from, to)
                case let (from?, nil, minutes?):
                    (start, end) = (from, from.addingTimeInterval(TimeInterval(minutes * 60)))
                case let (nil, to?, minutes?):
                    (start, end) = (to.addingTimeInterval(TimeInterval(-minutes * 60)), to)
                case let (nil, nil, minutes?):
                    let finish = try arguments.moment("ending", context)?.date ?? context.now
                    (start, end) = (finish.addingTimeInterval(TimeInterval(-minutes * 60)), finish)
                default:
                    throw CLIError.usage(
                        "Give --from and --to, or --minutes.",
                        hint: arguments.spec.usageLine
                    )
                }
                guard end > start else {
                    throw CLIError.usage("That session ends before it starts.", hint: nil)
                }

                let (entry, todo) = try context.write { db -> (ProgressEntry, Todo) in
                    let todo = try Resolve.task(db, arguments.positional(0) ?? "")
                    let entry = try ProgressRepository.addSession(
                        db,
                        taskID: todo.id,
                        from: start,
                        to: end,
                        note: arguments.string("note") ?? ""
                    )
                    return (entry, todo)
                }
                return one(entry, todo, context, verb: "Logged")
            }
        )
    }

    static var list: CommandSpec {
        CommandSpec(
            path: ["log", "list"],
            summary: "A task's timeline.",
            arguments: [.positional("id", "Task id or prefix.")],
            examples: ["cadence log list 9f2a1c3d --json"],
            run: { arguments, context in
                let (entries, todo) = try context.read { db -> ([ProgressEntry], Todo) in
                    let todo = try Resolve.task(db, arguments.positional(0) ?? "")
                    return (try ProgressRepository.entries(db, taskID: todo.id), todo)
                }
                guard !entries.isEmpty else { return Render.nothing("entries") }

                let tracked = entries.reduce(0) { $0 + $1.minutes(now: context.now) }
                return CLIResult(
                    json: .object([
                        ("taskId", .string(Resolve.short(todo.id))),
                        ("title", .string(todo.title)),
                        ("count", .int(entries.count)),
                        ("trackedMinutes", .int(tracked)),
                        ("entries", .array(entries.map { Render.entry($0, now: context.now) }))
                    ]),
                    text: (["\(todo.title)  (\(Render.duration(tracked)) tracked)"]
                        + entries.map { "  " + line($0, now: context.now, calendar: context.calendar) })
                        .joined(separator: "\n")
                )
            }
        )
    }

    static var edit: CommandSpec {
        CommandSpec(
            path: ["log", "edit"],
            summary: "Correct a log entry.",
            discussion: """
                Entries are addressed by their own id, which `log list` prints — \
                a task has many of them, so a task id would not say which.
                """,
            arguments: [
                .positional("id", "Log entry id or prefix."),
                .option("note", "text", "Replace the note."),
                .option("from", "when", "Move the start."),
                .option("to", "when", "Move the end."),
                .flag("clear-end", "Reopen it as a running session.")
            ],
            examples: [#"cadence log edit 4c8b2210 --to "16:30""#],
            run: { arguments, context in
                let touched = ["note", "from", "to", "clear-end"].filter { arguments.has($0) }
                guard !touched.isEmpty else {
                    throw CLIError.usage("Nothing to change.", hint: arguments.spec.usageLine)
                }
                let from = try arguments.moment("from", context)?.date
                let to = try arguments.moment("to", context)?.date

                let (entry, todo) = try context.write { db -> (ProgressEntry, Todo) in
                    var entry = try Resolve.entry(db, arguments.positional(0) ?? "")
                    if let note = arguments.string("note") { entry.note = note }
                    if let from { entry.startedAt = from }
                    if arguments.flag("clear-end") {
                        entry.endedAt = nil
                    } else if let to {
                        entry.endedAt = to
                    }
                    if let end = entry.endedAt, end < entry.startedAt {
                        throw CLIError.usage("That would end the entry before it starts.", hint: nil)
                    }
                    try ProgressRepository.update(db, entry)
                    guard let todo = try TodoRepository.fetch(db, id: entry.taskID) else {
                        throw CLIError.failure("The task this belongs to is gone.", hint: nil)
                    }
                    return (entry, todo)
                }
                return one(entry, todo, context, verb: "Updated")
            }
        )
    }

    static var remove: CommandSpec {
        CommandSpec(
            path: ["log", "rm"],
            summary: "Delete a log entry.",
            arguments: [.positional("id", "Log entry ids or prefixes.", repeatable: true)],
            examples: ["cadence log rm 4c8b2210"],
            run: { arguments, context in
                let removed = try context.write { db -> [ProgressEntry] in
                    try arguments.positionals.map { prefix in
                        let entry = try Resolve.entry(db, prefix)
                        try ProgressRepository.delete(db, id: entry.id)
                        return entry
                    }
                }
                return CLIResult(
                    json: .object([
                        ("ok", .bool(true)),
                        ("count", .int(removed.count)),
                        ("deleted", .array(removed.map { Render.entry($0, now: context.now) }))
                    ]),
                    text: removed
                        .map { "Deleted  " + line($0, now: context.now, calendar: context.calendar) }
                        .joined(separator: "\n")
                )
            }
        )
    }

    // MARK: - Shared

    static func line(_ entry: ProgressEntry, now: Date, calendar: Calendar) -> String {
        var parts = [Resolve.short(entry.id)]
        switch entry.kind {
        case .note:
            parts.append("note")
            parts.append(Render.dayStamp(entry.startedAt, now: now, calendar: calendar)
                + " " + Render.clock(entry.startedAt, calendar))
        case .session:
            parts.append(entry.isRunning
                ? "running \(Render.duration(entry.minutes(now: now)))"
                : Render.duration(entry.minutes(now: now)))
            let day = Render.dayStamp(entry.startedAt, now: now, calendar: calendar)
            let span = Render.clock(entry.startedAt, calendar)
                + (entry.endedAt.map { "–" + Render.clock($0, calendar) } ?? "–")
            parts.append("\(day) \(span)")
        }
        if !entry.note.isEmpty { parts.append(entry.note) }
        return parts.joined(separator: "  ")
    }

    private static func one(
        _ entry: ProgressEntry,
        _ todo: Todo,
        _ context: CLIContext,
        verb: String
    ) -> CLIResult {
        CLIResult(
            json: .object([
                ("ok", .bool(true)),
                ("entry", Render.entry(entry, now: context.now)),
                ("taskTitle", .string(todo.title))
            ]),
            text: verb + "  " + line(entry, now: context.now, calendar: context.calendar)
                + "  (" + todo.title + ")"
        )
    }
}
