import Foundation
import GRDB

/// `cadence block …` — the plan, as against `cadence log`, which is the record.
enum BlockCommands {

    static var spec: CommandSpec {
        CommandSpec(
            path: ["block"],
            summary: "Put a task on the calendar, move it, resize it, take it off.",
            discussion: """
                A task has at most one time block, so these are addressed by \
                task id rather than block id — there is never a second one to \
                pick between. Scheduling a task that was already scheduled \
                replaces the old block.

                The block's start is the task's date and the block's length is \
                the task's estimate; both follow automatically. Taking the \
                block off keeps the day and drops the time, so the task becomes \
                all-day work rather than losing its place entirely.
                """,
            children: [add, move, resize, remove]
        )
    }

    static var add: CommandSpec {
        CommandSpec(
            path: ["block", "add"],
            summary: "Schedule a task at a time.",
            arguments: [
                .positional("id", "Task id or prefix."),
                .option("at", "when", "When it starts."),
                .option("from", "when", "Start, when giving both ends."),
                .option("to", "when", "End, when giving both ends."),
                .option("duration", "duration", "How long, e.g. 45m or 1h30. Defaults to the estimate."),
                .flag("all-day", "Mark it as all-day work on that date.")
            ],
            examples: [
                #"cadence block add 9f2a1c3d --at "tomorrow 14:00" --duration 90m"#,
                #"cadence block add 9f2a1c3d --from "2026-12-20T09:00" --to "2026-12-20T10:30""#
            ],
            run: { arguments, context in
                let start = try arguments.moment("at", context) ?? arguments.moment("from", context)
                guard let start else {
                    throw CLIError.usage("Say when: --at, or --from with --to.", hint: When.grammar)
                }
                let end = try arguments.moment("to", context)
                let explicit = try arguments.minutes("duration")

                let detail = try context.write { db -> TodoDetail in
                    let todo = try Resolve.task(db, arguments.positional(0) ?? "")
                    let minutes: Int
                    if let end {
                        guard end.date > start.date else {
                            throw CLIError.usage("--to has to come after --from.", hint: nil)
                        }
                        minutes = max(5, Int(end.date.timeIntervalSince(start.date) / 60))
                    } else {
                        minutes = explicit
                            ?? todo.estimateMinutes
                            ?? context.planning.defaultEstimateMinutes
                    }
                    try TodoRepository.insertBlock(db, TimeBlock(
                        taskID: todo.id,
                        startAt: start.date,
                        endAt: start.date.addingTimeInterval(TimeInterval(minutes * 60)),
                        isAllDay: arguments.flag("all-day"),
                        createdAt: context.now
                    ))
                    guard let detail = try TodoRepository.fetchDetail(db, id: todo.id) else {
                        throw CLIError.failure("Task vanished.", hint: nil)
                    }
                    return detail
                }
                return TaskCommands.single(detail, context, verb: "Scheduled")
            }
        )
    }

    static var move: CommandSpec {
        CommandSpec(
            path: ["block", "move"],
            summary: "Move a scheduled task's block, keeping its length.",
            arguments: [
                .positional("id", "Task id or prefix."),
                .option("to", "when", "New start. A day with no time of day keeps the current time.",
                        required: true)
            ],
            examples: [
                #"cadence block move 9f2a1c3d --to "tomorrow 09:00""#,
                "cadence block move 9f2a1c3d --to friday"
            ],
            run: { arguments, context in
                guard let target = try arguments.moment("to", context) else {
                    throw CLIError.usage("--to is required.", hint: When.grammar)
                }
                let detail = try context.write { db -> TodoDetail in
                    let todo = try Resolve.task(db, arguments.positional(0) ?? "")
                    guard var block = try TimeBlock.fetchAll(
                        db,
                        sql: "SELECT * FROM time_block WHERE taskID = ? ORDER BY startAt",
                        arguments: [todo.id]
                    ).first else {
                        throw CLIError.failure(
                            "\(Resolve.short(todo.id)) is not scheduled.",
                            hint: "Use `cadence block add \(Resolve.short(todo.id)) --at <when>`."
                        )
                    }

                    // Moving to a bare day keeps the time of day, which is what
                    // dragging a block between columns does in the app.
                    let start: Date
                    if target.hasTimeOfDay {
                        start = target.date
                    } else {
                        let time = context.calendar.dateComponents([.hour, .minute], from: block.startAt)
                        guard let shifted = context.calendar.date(
                            bySettingHour: time.hour ?? 9,
                            minute: time.minute ?? 0,
                            second: 0,
                            of: target.date
                        ) else {
                            throw CLIError.failure("Could not place it on that day.", hint: nil)
                        }
                        start = shifted
                    }

                    let length = block.endAt.timeIntervalSince(block.startAt)
                    block.startAt = start
                    block.endAt = start.addingTimeInterval(length)
                    try TodoRepository.updateBlock(db, block)

                    guard let detail = try TodoRepository.fetchDetail(db, id: todo.id) else {
                        throw CLIError.failure("Task vanished.", hint: nil)
                    }
                    return detail
                }
                return TaskCommands.single(detail, context, verb: "Moved")
            }
        )
    }

    static var resize: CommandSpec {
        CommandSpec(
            path: ["block", "resize"],
            summary: "Change how long a scheduled task is booked for.",
            discussion: "The estimate follows, because they are one number.",
            arguments: [
                .positional("id", "Task id or prefix."),
                .option("duration", "duration", "New length, e.g. 45m or 2h.", required: true)
            ],
            examples: ["cadence block resize 9f2a1c3d --duration 2h"],
            run: { arguments, context in
                guard let minutes = try arguments.minutes("duration") else {
                    throw CLIError.usage("--duration is required.", hint: nil)
                }
                let detail = try context.write { db -> TodoDetail in
                    let todo = try Resolve.task(db, arguments.positional(0) ?? "")
                    let resized = try TodoRepository.setEstimate(db, taskID: todo.id, minutes: minutes)
                    guard resized else {
                        throw CLIError.failure(
                            "\(Resolve.short(todo.id)) is not scheduled, so there is nothing to resize.",
                            hint: "Its estimate is now \(Render.duration(minutes)); schedule it with "
                                + "`cadence block add \(Resolve.short(todo.id)) --at <when>`."
                        )
                    }
                    guard let detail = try TodoRepository.fetchDetail(db, id: todo.id) else {
                        throw CLIError.failure("Task vanished.", hint: nil)
                    }
                    return detail
                }
                return TaskCommands.single(detail, context, verb: "Resized")
            }
        )
    }

    static var remove: CommandSpec {
        CommandSpec(
            path: ["block", "rm"],
            summary: "Take a task off the calendar, keeping its day.",
            arguments: [.positional("id", "Task id or prefix.", repeatable: true)],
            examples: ["cadence block rm 9f2a1c3d"],
            run: { arguments, context in
                let details = try context.write { db -> [TodoDetail] in
                    try Resolve.tasks(db, arguments.positionals).compactMap { todo in
                        let blocks = try TimeBlock.fetchAll(
                            db,
                            sql: "SELECT * FROM time_block WHERE taskID = ?",
                            arguments: [todo.id]
                        )
                        guard !blocks.isEmpty else {
                            throw CLIError.failure(
                                "\(Resolve.short(todo.id)) is not scheduled.",
                                hint: nil
                            )
                        }
                        for block in blocks { try TodoRepository.deleteBlock(db, id: block.id) }
                        return try TodoRepository.fetchDetail(db, id: todo.id)
                    }
                }
                return TaskCommands.many(details, context, verb: "Unscheduled")
            }
        )
    }
}
