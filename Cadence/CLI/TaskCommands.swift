import Foundation
import GRDB

/// `cadence task …`
enum TaskCommands {

    static var spec: CommandSpec {
        CommandSpec(
            path: ["task"],
            summary: "Create, find and change tasks.",
            discussion: """
                A task has one date and at most one time block, and the date is \
                the block's start. A scheduled task's estimate is its block's \
                length. Those two rules are maintained by the store, not by \
                this tool, so `--estimate` on a scheduled task resizes its \
                block and moving the block moves the date — whichever way round \
                you ask for it.
                """,
            children: [add, list, show, edit, done, reopen, remove, move, tag, untag]
        )
    }

    // MARK: - add

    static var add: CommandSpec {
        CommandSpec(
            path: ["task", "add"],
            summary: "File a new task.",
            discussion: """
                The text is read with the same grammar as the app's quick \
                capture: #tag, @project, !high, ~45m, and date phrases such as \
                "tomorrow 2pm". Anything given as an explicit option wins over \
                what the text said, so an agent can be unambiguous without \
                giving up the shorthand. Pass --raw to take the text as a \
                literal title.

                A tag that does not exist is created. A project that does not \
                exist is an error naming the ones that do — a typo should not \
                quietly invent a place for your work to disappear into.

                Giving a time of day (--at, or "2pm" in the text) schedules a \
                time block; giving only a day (--due) sets a due date.

                --repeat, or "every month on the 1st" in the text, makes it \
                come round again: finishing it files the next one. With no day \
                given it starts on the first the rule falls on, today included.
                "until Dec 31" after the rule makes that the last day.
                """,
            arguments: [
                .positional("text", "Title, optionally with #tag @project !priority ~estimate and a date."),
                .option("title", "text", "Use this as the title, ignoring the text's own."),
                .option("project", "name", "Put it in this project."),
                .option("tag", "name", "Add this tag. Repeatable.", repeatable: true),
                .option("priority", "level", "How much it matters.", choices: ["none", "low", "medium", "high"]),
                .option("estimate", "duration", "How long you expect it to take, e.g. 45m or 1h30."),
                .option("due", "when", "The day it is due."),
                .option("at", "when", "Schedule a time block starting here."),
                .option("defer", "when", "Hide it until this day."),
                .option("repeat", "rule", "How often it comes round, e.g. \"every month on the 1st\"."),
                .option("notes", "text", "Longer description."),
                .option("parent", "id", "Make it a subtask of this task."),
                .option("status", "status", "File it in this state.", choices: TodoStatus.selectable.map(\.rawValue)),
                .flag("raw", "Do not read sigils or dates out of the text.")
            ],
            examples: [
                #"cadence task add "Write the release notes #work ~45m tomorrow 2pm""#,
                #"cadence task add "Write the release notes" --project Cadence --estimate 45m --at "tomorrow 14:00""#,
                #"cadence task add "Check the card statement" --repeat "every month on the 1st""#,
                #"cadence task add "Check the signature" --parent 9f2a1c3d --json"#
            ],
            run: runAdd
        )
    }

    private static func runAdd(_ arguments: Invocation, _ context: CLIContext) throws -> CLIResult {
        let text = arguments.positionals.joined(separator: " ")
        let parsed = arguments.flag("raw")
            ? ParsedCapture(title: text)
            : CaptureParser.parse(text, now: context.now, calendar: context.calendar)

        let title = (arguments.string("title") ?? parsed.title)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else {
            throw CLIError.usage(
                "That leaves no title.",
                hint: "Everything in the text was read as a tag, project or date. Pass --raw to keep it literal."
            )
        }

        let priority = try arguments.string("priority").map(Render.priority(from:)) ?? parsed.priority
        let status = try arguments.string("status").map(Render.status(from:)) ?? .todo
        let estimate = try arguments.minutes("estimate") ?? parsed.estimateMinutes

        let due = try arguments.moment("due", context)
        let at = try arguments.moment("at", context)
        let deferUntil = try arguments.moment("defer", context)

        // An explicit --at beats a time read out of the text; an explicit --due
        // beats a date read out of it.
        var scheduledAt = at?.date ?? parsed.scheduledAt
        var dueAt = due?.startOfDay(context.calendar)
            ?? (scheduledAt == nil ? parsed.dueAt : nil)

        let asked = try arguments.repeatRule("repeat", context)
        let repeats = asked ?? parsed.repeats
        if repeats != nil, arguments.has("parent") {
            throw CLIError.usage("A subtask cannot repeat.", hint: "Repeat the task it is under, and it comes round too.")
        }
        // With a day given, that is the day. Otherwise it is the rule's first.
        if let asked, due == nil, at == nil, parsed.dateIsImplied || (parsed.dueAt == nil && parsed.scheduledAt == nil) {
            let today = context.calendar.startOfDay(for: context.now)
            let first = asked.first(onOrAfter: today, calendar: context.calendar)
            if scheduledAt != nil, let time = parsed.scheduledAt.map({ context.calendar.dateComponents([.hour, .minute], from: $0) }) {
                scheduledAt = context.calendar.date(
                    bySettingHour: time.hour ?? 9, minute: time.minute ?? 0, second: 0, of: first
                )
            } else {
                dueAt = first
            }
        }

        let tagNames = arguments.strings("tag").isEmpty ? parsed.tagNames : arguments.strings("tag")
        let defaultEstimate = context.planning.defaultEstimateMinutes

        let detail = try context.write { db -> TodoDetail in
            var projectID: String?
            if let name = arguments.string("project") ?? parsed.projectName {
                projectID = try Resolve.project(db, name).id
            }
            var parentID: String?
            if let parent = arguments.string("parent") {
                parentID = try Resolve.task(db, parent).id
            }

            var todo = Todo(
                title: title,
                notes: arguments.string("notes") ?? "",
                status: status,
                priority: priority,
                estimateMinutes: estimate,
                projectID: projectID,
                parentID: parentID,
                dueAt: dueAt,
                deferAt: deferUntil?.startOfDay(context.calendar),
                sortOrder: try TodoRepository.nextSortOrder(db, parentID: parentID),
                createdAt: context.now,
                updatedAt: context.now
            )
            // Without a time it is done and was never finished: in no list.
            if status.isTerminal { todo.completedAt = context.now }
            if let repeats {
                todo.setRepeat(repeats, on: scheduledAt ?? dueAt ?? context.now, calendar: context.calendar)
                todo.status = .todo
                todo.completedAt = nil
            }
            let tagIDs = try tagNames.map { try CatalogRepository.findOrCreateTag(db, named: $0).id }
            _ = try TodoRepository.insert(db, todo, tagIDs: tagIDs)

            if let scheduledAt {
                let minutes = estimate ?? defaultEstimate
                try TodoRepository.insertBlock(db, TimeBlock(
                    taskID: todo.id,
                    startAt: scheduledAt,
                    endAt: scheduledAt.addingTimeInterval(TimeInterval(minutes * 60)),
                    createdAt: context.now
                ))
            }
            // Filed already finished, it still has a next one.
            if todo.status != status {
                try TodoRepository.setStatus(db, id: todo.id, status: status, now: context.now, calendar: context.calendar)
            }
            guard let detail = try TodoRepository.fetchDetail(db, id: todo.id) else {
                throw CLIError.failure("The task was written but could not be read back.", hint: nil)
            }
            return detail
        }

        return single(detail, context, verb: "Added")
    }

    // MARK: - list

    static var list: CommandSpec {
        CommandSpec(
            path: ["task", "list"],
            summary: "List tasks.",
            discussion: """
                With nothing given, lists Today. --list, --project and --tag \
                each choose a different list and only one of them applies; \
                --project and --tag are filters in the app's sense, meaning \
                they list everything filed there rather than narrowing Today.

                Today holds what is due today, what is scheduled today, what is \
                being timed, and — unless --no-overdue — work carried over from \
                earlier days. Upcoming is all of that and everything else with \
                a date, however far off. Anytime is what has no date. Between \
                them those two hold everything open.
                """,
            arguments: [
                .option("list", "name", "A smart list.",
                        choices: SmartList.allCases.map(\.rawValue), default: "today"),
                .option("project", "name", "Everything in this project."),
                .option("tag", "name", "Everything with this tag."),
                .option("search", "text", "Only tasks with every one of these words in the title, the notes, the log, the project or a tag."),
                .option("group", "by", "Group the results.",
                        choices: TodoGrouping.allCases.map(\.rawValue)),
                .option("sort", "by", "Order within each group.", choices: TodoSort.allCases.map(\.rawValue), default: "manual"),
                .option("limit", "n", "Stop after this many."),
                .flag("completed", "Include finished tasks."),
                .flag("no-overdue", "Leave work carried over from earlier days out of Today and Upcoming."),
                .flag("flat", "One line per task, no section headings.")
            ],
            examples: [
                "cadence task list",
                "cadence task list --list upcoming --json",
                "cadence task list --project Cadence --completed",
                "cadence task list --tag work --sort priority"
            ],
            run: runList
        )
    }

    private static func runList(_ arguments: Invocation, _ context: CLIContext) throws -> CLIResult {
        let chosen = ["list", "project", "tag"].filter { arguments.has($0) }
        guard chosen.count <= 1 else {
            throw CLIError.usage(
                "Give only one of --list, --project, --tag — they are three different lists.",
                hint: "Use --search to narrow whichever one you pick."
            )
        }

        var query = TodoQuery()
        query.showsCompleted = arguments.flag("completed")
        query.searchText = arguments.string("search") ?? ""
        query.showsOverdue = !arguments.flag("no-overdue")
        if let sort = arguments.string("sort").flatMap(TodoSort.init(rawValue:)) { query.sort = sort }
        if let group = arguments.string("group").flatMap(TodoGrouping.init(rawValue:)) {
            query.grouping = group
        }

        let sections = try context.read { db -> [TodoSection] in
            if let name = arguments.string("project") {
                query.selection = .project(try Resolve.project(db, name).id)
            } else if let name = arguments.string("tag") {
                query.selection = .tag(try Resolve.tag(db, name).id)
            } else if let name = arguments.string("list").flatMap(SmartList.init(rawValue:)) {
                query.selection = .smart(name)
            }
            let rows = try TodoRepository.fetchDetails(
                db, query: query, now: context.now, calendar: context.calendar
            )
            return TodoGrouper.sections(
                rows: rows, query: query, now: context.now, calendar: context.calendar
            )
        }

        var limited = sections
        if let limit = try arguments.int("limit"), limit >= 0 {
            var remaining = limit
            limited = sections.compactMap { section in
                guard remaining > 0 else { return nil }
                var copy = section
                copy.items = Array(section.items.prefix(remaining))
                remaining -= copy.items.count
                return copy.items.isEmpty ? nil : copy
            }
        }

        let total = limited.reduce(0) { $0 + $1.items.count }
        guard total > 0 else { return Render.nothing("tasks") }

        let flat = arguments.flag("flat") || limited.count == 1 && limited[0].title.isEmpty
        var lines: [String] = []
        for section in limited {
            if !flat && !section.title.isEmpty {
                if !lines.isEmpty { lines.append("") }
                lines.append("\(section.title)  (\(section.items.count))")
            }
            lines.append(contentsOf: section.items.map {
                Render.line($0, now: context.now, calendar: context.calendar)
            })
        }

        let json: JSONValue = .object([
            ("count", .int(total)),
            ("sections", .array(limited.map { section in
                .object([
                    ("title", .string(section.title)),
                    ("count", .int(section.items.count)),
                    ("tasks", .array(section.items.map {
                        Render.task($0, now: context.now, calendar: context.calendar)
                    }))
                ])
            })),
            ("tasks", .array(limited.flatMap(\.items).map {
                Render.task($0, now: context.now, calendar: context.calendar)
            }))
        ])
        return CLIResult(json: json, text: lines.joined(separator: "\n"))
    }

    // MARK: - show

    static var show: CommandSpec {
        CommandSpec(
            path: ["task", "show"],
            summary: "Everything about one task.",
            discussion: "Includes its subtasks, its time block and its whole progress timeline.",
            arguments: [.positional("id", "Task id, or any unambiguous prefix of one.")],
            examples: ["cadence task show 9f2a1c3d --json"],
            run: { arguments, context in
                let detail = try context.read { db -> TodoDetail in
                    let todo = try Resolve.task(db, arguments.positional(0) ?? "")
                    guard let detail = try TodoRepository.fetchDetail(db, id: todo.id) else {
                        throw CLIError.failure("Task \(Resolve.short(todo.id)) vanished.", hint: nil)
                    }
                    return detail
                }
                return describe(detail, context)
            }
        )
    }

    // MARK: - edit

    static var edit: CommandSpec {
        CommandSpec(
            path: ["task", "edit"],
            summary: "Change a task's fields.",
            discussion: """
                Only what you name changes. The --clear-* flags are how a field \
                is emptied: passing an empty string would be indistinguishable \
                from not passing it.

                Editing --estimate on a scheduled task resizes its time block, \
                because the estimate and the block's length are one number.

                A repeating task is one task at a time. Finishing or \
                cancelling it files the next, with the same title, notes, \
                project, tags, time and subtasks, on the first day the rule \
                falls on that has not gone by. Changing its date moves this one \
                and not those after it. --clear-repeat makes this the last, and \
                "every monday until Dec 31" gives the last day ahead of time.
                """,
            arguments: [
                .positional("id", "Task id or prefix."),
                .option("title", "text", "New title."),
                .option("notes", "text", "Replace the notes."),
                .option("status", "status", "Move it to this state.", choices: TodoStatus.selectable.map(\.rawValue)),
                .option("priority", "level", "How much it matters.", choices: ["none", "low", "medium", "high"]),
                .option("estimate", "duration", "Expected length. Resizes the block if there is one."),
                .option("project", "name", "Move it to this project."),
                .option("due", "when", "Set the due day."),
                .option("defer", "when", "Hide it until this day."),
                .option("repeat", "rule", "How often it comes round, e.g. \"every 2 weeks on monday\"."),
                .option("parent", "id", "Make it a subtask of this task."),
                .flag("clear-estimate", "Remove the estimate."),
                .flag("clear-project", "Take it out of its project."),
                .flag("clear-due", "Remove the due date."),
                .flag("clear-defer", "Stop deferring it."),
                .flag("clear-repeat", "Stop it repeating: this is the last one."),
                .flag("clear-parent", "Promote it out of its parent."),
                .flag("clear-notes", "Empty the notes.")
            ],
            examples: [
                "cadence task edit 9f2a1c3d --priority high --estimate 2h",
                "cadence task edit 9f2a1c3d --clear-due"
            ],
            run: runEdit
        )
    }

    private static func runEdit(_ arguments: Invocation, _ context: CLIContext) throws -> CLIResult {
        let touched = arguments.spec.arguments
            .filter { $0.kind != .positional && arguments.has($0.name) }
        guard !touched.isEmpty else {
            throw CLIError.usage("Nothing to change.", hint: arguments.spec.usageLine)
        }

        let detail = try context.write { db -> TodoDetail in
            var todo = try Resolve.task(db, arguments.positional(0) ?? "")

            if let title = arguments.string("title") {
                let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else {
                    throw CLIError.usage("A task needs a title.", hint: nil)
                }
                todo.title = trimmed
            }
            if arguments.flag("clear-notes") { todo.notes = "" }
            if let notes = arguments.string("notes") { todo.notes = notes }
            if let priority = arguments.string("priority") { todo.priority = try Render.priority(from: priority) }
            if arguments.flag("clear-project") { todo.projectID = nil }
            if let name = arguments.string("project") { todo.projectID = try Resolve.project(db, name).id }
            if arguments.flag("clear-due") { todo.dueAt = nil }
            if let due = try arguments.day("due", context) { todo.dueAt = due }
            if arguments.flag("clear-defer") { todo.deferAt = nil }
            if let until = try arguments.day("defer", context) { todo.deferAt = until }
            if arguments.flag("clear-parent") { todo.parentID = nil }
            if let parent = arguments.string("parent") {
                let resolved = try Resolve.task(db, parent)
                guard resolved.id != todo.id else {
                    throw CLIError.usage("A task cannot be its own parent.", hint: nil)
                }
                todo.parentID = resolved.id
            }
            let repeats = try arguments.repeatRule("repeat", context)
            if repeats != nil, todo.parentID != nil {
                throw CLIError.usage("A subtask cannot repeat.", hint: "Repeat the task it is under, and it comes round too.")
            }

            todo.updatedAt = context.now
            try TodoRepository.update(db, todo)

            // After the row, because `setEstimate` resizes the block and reads
            // the task back as it does it.
            if arguments.flag("clear-estimate") {
                _ = try TodoRepository.setEstimate(db, taskID: todo.id, minutes: nil)
            } else if let minutes = try arguments.minutes("estimate") {
                _ = try TodoRepository.setEstimate(db, taskID: todo.id, minutes: minutes)
            }
            if arguments.flag("clear-repeat") || repeats != nil {
                try TodoRepository.setRepeat(
                    db, id: todo.id, rule: repeats, keepingDate: arguments.has("due"),
                    now: context.now, calendar: context.calendar
                )
            }
            // Last, so that the next of a repeating task is made from all of it.
            if let status = try arguments.string("status").map(Render.status(from:)), status != todo.status {
                try TodoRepository.setStatus(db, id: todo.id, status: status, now: context.now, calendar: context.calendar)
            }

            guard let detail = try TodoRepository.fetchDetail(db, id: todo.id) else {
                throw CLIError.failure("Task vanished mid-edit.", hint: nil)
            }
            return detail
        }

        return single(detail, context, verb: "Updated")
    }

    // MARK: - done / reopen

    static var done: CommandSpec {
        CommandSpec(
            path: ["task", "done"],
            summary: "Mark tasks finished.",
            discussion: """
                Stops any timer running on them first, so the time spent is \
                recorded rather than left open and later truncated. Of a \
                repeating task, the next one is filed and is in the answer as \
                "next".
                """,
            arguments: [
                .positional("id", "Task ids or prefixes.", repeatable: true),
                .option("note", "text", "Log this against the task as you finish it.")
            ],
            examples: ["cadence task done 9f2a1c3d", "cadence task done 9f2a 7b31 --note \"shipped\""],
            run: { arguments, context in
                let note = arguments.string("note")
                var next: [TodoDetail] = []
                let details = try context.write { db -> [TodoDetail] in
                    try Resolve.tasks(db, arguments.positionals).compactMap { todo in
                        _ = try ProgressRepository.stopSession(db, taskID: todo.id, at: context.now)
                        if let note { _ = try ProgressRepository.addNote(db, taskID: todo.id, text: note, at: context.now) }
                        try TodoRepository.complete(db, id: todo.id, now: context.now, calendar: context.calendar)
                        if todo.repeatRule != nil,
                           let made = try TodoRepository.fetchDetail(db, id: TodoRepository.successorID(of: todo.id)) {
                            next.append(made)
                        }
                        return try TodoRepository.fetchDetail(db, id: todo.id)
                    }
                }
                return many(details, context, verb: "Completed", next: next)
            }
        )
    }

    static var reopen: CommandSpec {
        CommandSpec(
            path: ["task", "reopen"],
            summary: "Put finished tasks back on the list.",
            arguments: [.positional("id", "Task ids or prefixes.", repeatable: true)],
            examples: ["cadence task reopen 9f2a1c3d"],
            run: { arguments, context in
                let details = try context.write { db -> [TodoDetail] in
                    try Resolve.tasks(db, arguments.positionals).compactMap { todo in
                        try TodoRepository.setStatus(db, id: todo.id, status: .todo, now: context.now)
                        return try TodoRepository.fetchDetail(db, id: todo.id)
                    }
                }
                return many(details, context, verb: "Reopened")
            }
        )
    }

    // MARK: - rm

    static var remove: CommandSpec {
        CommandSpec(
            path: ["task", "rm"],
            summary: "Delete tasks for good.",
            discussion: """
                This is the one command here that cannot be taken back: the \
                app's undo stack does not see writes from outside it. Deleting \
                a task takes its subtasks, its tags, its block and its recorded \
                time with it, so anything with subtasks or logged time needs \
                --force. If you meant "I am not doing this", `task edit <id> \
                --status cancelled` keeps the record.
                """,
            arguments: [
                .positional("id", "Task ids or prefixes.", repeatable: true),
                .flag("force", "Delete even when there are subtasks or recorded time.")
            ],
            examples: ["cadence task rm 9f2a1c3d"],
            run: { arguments, context in
                let removed = try context.write { db -> [(Todo, Int, Int)] in
                    var out: [(Todo, Int, Int)] = []
                    for todo in try Resolve.tasks(db, arguments.positionals) {
                        let children = try Int.fetchOne(
                            db, sql: "SELECT COUNT(*) FROM task WHERE parentID = ?", arguments: [todo.id]
                        ) ?? 0
                        let entries = try Int.fetchOne(
                            db, sql: "SELECT COUNT(*) FROM progress_entry WHERE taskID = ?", arguments: [todo.id]
                        ) ?? 0
                        if (children > 0 || entries > 0) && !arguments.flag("force") {
                            var reasons: [String] = []
                            if children > 0 { reasons.append("\(children) subtask(s)") }
                            if entries > 0 { reasons.append("\(entries) log entr(ies)") }
                            throw CLIError.failure(
                                "\(Resolve.short(todo.id)) '\(todo.title)' has "
                                    + reasons.joined(separator: " and ") + ".",
                                hint: "Pass --force to delete it all, or `task edit "
                                    + "\(Resolve.short(todo.id)) --status cancelled` to keep the record."
                            )
                        }
                        try TodoRepository.delete(db, id: todo.id)
                        out.append((todo, children, entries))
                    }
                    return out
                }

                let lines = removed.map { "Deleted  \(Resolve.short($0.0.id))  \($0.0.title)" }
                return CLIResult(
                    json: .object([
                        ("ok", .bool(true)),
                        ("count", .int(removed.count)),
                        ("deleted", .array(removed.map { todo, children, entries in
                            .object([
                                ("id", .string(Resolve.short(todo.id))),
                                ("fullId", .string(todo.id)),
                                ("title", .string(todo.title)),
                                ("subtasksDeleted", .int(children)),
                                ("logEntriesDeleted", .int(entries))
                            ])
                        }))
                    ]),
                    text: lines.joined(separator: "\n")
                )
            }
        )
    }

    // MARK: - move

    static var move: CommandSpec {
        CommandSpec(
            path: ["task", "move"],
            summary: "Move a task to another day, or to another place in the list.",
            discussion: """
                --day moves the work: if the task has a time block the block \
                moves and keeps its time of day, and if it has not, its due \
                date moves. --before and --after are the manual order the list \
                is arranged in by hand.
                """,
            arguments: [
                .positional("id", "Task id or prefix."),
                .option("day", "when", "Move it to this day."),
                .option("before", "id", "Place it directly above this task."),
                .option("after", "id", "Place it directly below this task.")
            ],
            examples: [
                "cadence task move 9f2a1c3d --day tomorrow",
                "cadence task move 9f2a1c3d --after 7b31aa02"
            ],
            run: { arguments, context in
                let given = ["day", "before", "after"].filter { arguments.has($0) }
                guard given.count == 1 else {
                    throw CLIError.usage(
                        given.isEmpty ? "Say where to: --day, --before or --after."
                            : "Give one of --day, --before, --after.",
                        hint: arguments.spec.usageLine
                    )
                }

                let detail = try context.write { db -> TodoDetail in
                    let todo = try Resolve.task(db, arguments.positional(0) ?? "")
                    if let day = try arguments.day("day", context) {
                        try TodoRepository.moveToDay(db, id: todo.id, day: day, calendar: context.calendar)
                    } else if let target = arguments.string("before") ?? arguments.string("after") {
                        let anchor = try Resolve.task(db, target)
                        guard anchor.id != todo.id else {
                            throw CLIError.usage("A task cannot be placed relative to itself.", hint: nil)
                        }
                        try TodoRepository.reorder(
                            db, ids: [todo.id],
                            relativeTo: anchor.id,
                            placeAfter: arguments.has("after")
                        )
                    }
                    guard let detail = try TodoRepository.fetchDetail(db, id: todo.id) else {
                        throw CLIError.failure("Task vanished mid-move.", hint: nil)
                    }
                    return detail
                }
                return single(detail, context, verb: "Moved")
            }
        )
    }

    // MARK: - tag / untag

    static var tag: CommandSpec {
        CommandSpec(
            path: ["task", "tag"],
            summary: "Add tags to a task.",
            discussion: "A tag that does not exist yet is created, the same as typing #name into the app.",
            arguments: [
                .positional("id", "Task id or prefix."),
                .positional("name", "Tag names.", repeatable: true)
            ],
            examples: ["cadence task tag 9f2a1c3d work deep"],
            run: { arguments, context in try changeTags(arguments, context, adding: true) }
        )
    }

    static var untag: CommandSpec {
        CommandSpec(
            path: ["task", "untag"],
            summary: "Take tags off a task.",
            discussion: "The tag itself survives; use `cadence tag rm` to get rid of it everywhere.",
            arguments: [
                .positional("id", "Task id or prefix."),
                .positional("name", "Tag names.", repeatable: true)
            ],
            examples: ["cadence task untag 9f2a1c3d deep"],
            run: { arguments, context in try changeTags(arguments, context, adding: false) }
        )
    }

    private static func changeTags(
        _ arguments: Invocation,
        _ context: CLIContext,
        adding: Bool
    ) throws -> CLIResult {
        let names = Array(arguments.positionals.dropFirst())
        guard !names.isEmpty else {
            throw CLIError.usage("Name at least one tag.", hint: arguments.spec.usageLine)
        }

        let detail = try context.write { db -> TodoDetail in
            let todo = try Resolve.task(db, arguments.positional(0) ?? "")
            guard let current = try TodoRepository.fetchDetail(db, id: todo.id) else {
                throw CLIError.failure("Task vanished.", hint: nil)
            }
            var ids = current.tags.map(\.id)
            if adding {
                for name in names {
                    let tag = try CatalogRepository.findOrCreateTag(db, named: name)
                    if !ids.contains(tag.id) { ids.append(tag.id) }
                }
            } else {
                let removing = Set(names.map { $0.lowercased() })
                ids = current.tags.filter { !removing.contains($0.name.lowercased()) }.map(\.id)
            }
            try TodoRepository.setTags(db, taskID: todo.id, tagIDs: ids)
            guard let updated = try TodoRepository.fetchDetail(db, id: todo.id) else {
                throw CLIError.failure("Task vanished.", hint: nil)
            }
            return updated
        }
        return single(detail, context, verb: adding ? "Tagged" : "Untagged")
    }

    // MARK: - Shared output

    static func single(_ detail: TodoDetail, _ context: CLIContext, verb: String) -> CLIResult {
        CLIResult(
            json: .object([
                ("ok", .bool(true)),
                ("task", Render.task(detail, now: context.now, calendar: context.calendar))
            ]),
            text: verb + "  " + Render.line(detail, now: context.now, calendar: context.calendar)
        )
    }

    static func many(
        _ details: [TodoDetail], _ context: CLIContext, verb: String, next: [TodoDetail] = []
    ) -> CLIResult {
        var json: [(String, JSONValue)] = [
            ("ok", .bool(true)),
            ("count", .int(details.count)),
            ("tasks", .array(details.map {
                Render.task($0, now: context.now, calendar: context.calendar)
            }))
        ]
        if !next.isEmpty {
            json.append(("next", .array(next.map {
                Render.task($0, now: context.now, calendar: context.calendar)
            })))
        }
        return CLIResult(
            json: .object(json),
            text: (details.map { (verb, $0) } + next.map { ("Next", $0) })
                .map { verb, detail in verb + "  " + Render.line(detail, now: context.now, calendar: context.calendar) }
                .joined(separator: "\n")
        )
    }

    /// The long form: the task, its subtasks and its timeline.
    static func describe(_ detail: TodoDetail, _ context: CLIContext) -> CLIResult {
        var lines = [Render.line(detail, now: context.now, calendar: context.calendar)]

        if !detail.todo.notes.isEmpty {
            lines.append("")
            lines.append(contentsOf: detail.todo.notes
                .split(separator: "\n", omittingEmptySubsequences: false)
                .map { "  " + $0 })
        }
        if !detail.children.isEmpty {
            lines.append("")
            lines.append("Subtasks  (\(detail.completedChildCount)/\(detail.children.count))")
            lines.append(contentsOf: detail.children.map {
                "  " + Render.line($0, now: context.now, calendar: context.calendar)
            })
        }
        if !detail.progressEntries.isEmpty {
            lines.append("")
            lines.append("Log  (\(Render.duration(detail.progress.trackedMinutes(now: context.now))) tracked)")
            lines.append(contentsOf: detail.progressEntries.map {
                "  " + LogCommands.line($0, now: context.now, calendar: context.calendar)
            })
        }

        var json: [(String, JSONValue)] = [
            ("task", Render.task(detail, now: context.now, calendar: context.calendar))
        ]
        json.append(("log", .array(detail.progressEntries.map {
            Render.entry($0, now: context.now)
        })))
        return CLIResult(json: .object(json), text: lines.joined(separator: "\n"))
    }
}
