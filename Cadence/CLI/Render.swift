import Foundation

/// One definition of what each record looks like coming out of this tool.
///
/// Every command that returns a task returns this shape, so an agent learns it
/// once. The plain-text renderings live beside the JSON on purpose: when a
/// field is added, both forms are in the same place and the one nobody is
/// looking at does not get forgotten.
enum Render {

    // MARK: - Tasks

    static func task(_ detail: TodoDetail, now: Date, calendar: Calendar) -> JSONValue {
        let todo = detail.todo
        let block = detail.blocks.first

        var pairs: [(String, JSONValue)] = [
            ("id", .string(Resolve.short(todo.id))),
            ("fullId", .string(todo.id)),
            ("title", .string(todo.title)),
            ("status", .string(todo.status.rawValue)),
            ("priority", .string(todo.priority.rawValue == 0 ? "none" : priorityName(todo.priority))),
            ("estimateMinutes", .of(todo.estimateMinutes)),
            ("project", detail.project.map(project) ?? .null),
            ("tags", .array(detail.tags.map { .string($0.name) })),
            ("dueAt", .of(todo.dueAt)),
            ("deferAt", .of(todo.deferAt)),
            ("repeat", todo.repeats.map { .string($0.phrase) } ?? .null),
            ("block", block.map(self.block) ?? .null),
            ("trackedMinutes", .int(detail.progress.trackedMinutes(now: now))),
            ("isRunning", .bool(detail.progress.isRunning)),
            ("notes", .string(todo.notes))
        ]

        if todo.parentID != nil {
            pairs.append(("parentId", .of(todo.parentID.map(Resolve.short))))
        }
        if !detail.children.isEmpty {
            pairs.append(("subtasks", .array(detail.children.map { task($0, now: now, calendar: calendar) })))
        }
        pairs.append(contentsOf: [
            ("createdAt", .of(todo.createdAt)),
            ("updatedAt", .of(todo.updatedAt)),
            ("completedAt", .of(todo.completedAt)),
            ("url", .string("cadence://show?id=\(todo.id)"))
        ])
        return .object(pairs)
    }

    static func project(_ project: Project) -> JSONValue {
        .object([
            ("id", .string(Resolve.short(project.id))),
            ("name", .string(project.name)),
            ("colorHex", .string(project.colorHex)),
            ("archived", .bool(project.isArchived))
        ])
    }

    static func tag(_ tag: Tag) -> JSONValue {
        .object([
            ("id", .string(Resolve.short(tag.id))),
            ("name", .string(tag.name)),
            ("colorHex", .string(tag.colorHex))
        ])
    }

    static func block(_ block: TimeBlock) -> JSONValue {
        .object([
            ("id", .string(Resolve.short(block.id))),
            ("startAt", .string(ISO.string(block.startAt))),
            ("endAt", .string(ISO.string(block.endAt))),
            ("minutes", .int(block.durationMinutes)),
            ("isAllDay", .bool(block.isAllDay))
        ])
    }

    static func entry(_ entry: ProgressEntry, now: Date) -> JSONValue {
        .object([
            ("id", .string(Resolve.short(entry.id))),
            ("fullId", .string(entry.id)),
            ("taskId", .string(Resolve.short(entry.taskID))),
            ("kind", .string(entry.kind.rawValue)),
            ("note", .string(entry.note)),
            ("startedAt", .string(ISO.string(entry.startedAt))),
            ("endedAt", .of(entry.endedAt)),
            ("minutes", .int(entry.minutes(now: now))),
            ("isRunning", .bool(entry.isRunning))
        ])
    }

    // MARK: - Plain text

    /// One task, one line: enough to decide what to do next without a second
    /// call, and short enough that fifty of them are still a list.
    static func line(_ detail: TodoDetail, now: Date, calendar: Calendar) -> String {
        let todo = detail.todo
        var parts = [Resolve.short(todo.id), statusMark(todo), todo.title]

        var trailing: [String] = []
        if let block = detail.blocks.first {
            trailing.append(block.isAllDay
                ? dayStamp(block.startAt, now: now, calendar: calendar)
                : "\(dayStamp(block.startAt, now: now, calendar: calendar)) \(clock(block.startAt, calendar))"
                    + "–\(clock(block.endAt, calendar))")
        } else if let due = todo.dueAt {
            trailing.append("due \(dayStamp(due, now: now, calendar: calendar))")
        }
        if let defer_ = todo.deferAt, defer_ > now {
            trailing.append("deferred to \(dayStamp(defer_, now: now, calendar: calendar))")
        }
        if let rule = todo.repeats { trailing.append(rule.phrase) }
        if let project = detail.project { trailing.append("@\(project.name)") }
        trailing.append(contentsOf: detail.tags.map { "#\($0.name)" })
        if todo.priority != .none { trailing.append("!\(priorityName(todo.priority))") }
        if let estimate = todo.estimateMinutes { trailing.append("~\(duration(estimate))") }
        if detail.progress.isRunning {
            trailing.append("timing \(duration(detail.progress.trackedMinutes(now: now)))")
        } else if detail.progress.trackedSeconds > 0 {
            trailing.append("logged \(duration(detail.progress.trackedMinutes(now: now)))")
        }
        if !detail.children.isEmpty {
            trailing.append("\(detail.completedChildCount)/\(detail.children.count) subtasks")
        }

        if !trailing.isEmpty { parts.append("(" + trailing.joined(separator: ", ") + ")") }
        return parts.joined(separator: "  ")
    }

    static func statusMark(_ todo: Todo) -> String {
        switch todo.status {
        case .done: return "[x]"
        case .cancelled: return "[-]"
        case .doing: return "[>]"
        case .inbox, .todo: return "[ ]"
        }
    }

    static func priorityName(_ priority: Priority) -> String {
        switch priority {
        case .none: return "none"
        case .low: return "low"
        case .medium: return "medium"
        case .high: return "high"
        }
    }

    static func priority(from text: String) throws -> Priority {
        switch text.lowercased() {
        case "none", "0": return .none
        case "low", "1": return .low
        case "medium", "med", "2": return .medium
        case "high", "3": return .high
        default:
            throw CLIError.usage(
                "Unknown priority '\(text)'.",
                hint: "One of: none, low, medium, high."
            )
        }
    }

    static func status(from text: String) throws -> TodoStatus {
        guard let status = TodoStatus(rawValue: text.lowercased()) else {
            throw CLIError.usage(
                "Unknown status '\(text)'.",
                hint: "One of: " + TodoStatus.selectable.map(\.rawValue).joined(separator: ", ") + "."
            )
        }
        return status
    }

    /// `90` → `1h30m`, `45` → `45m`. The same spelling the parser accepts back.
    static func duration(_ minutes: Int) -> String {
        guard minutes >= 60 else { return "\(minutes)m" }
        let hours = minutes / 60
        let rest = minutes % 60
        return rest == 0 ? "\(hours)h" : "\(hours)h\(rest)m"
    }

    static func clock(_ date: Date, _ calendar: Calendar) -> String {
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        return String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0)
    }

    /// `today`, `tomorrow`, `Fri`, or a date — whichever says the most in the
    /// fewest characters from where the reader is standing.
    static func dayStamp(_ date: Date, now: Date, calendar: Calendar) -> String {
        let day = calendar.startOfDay(for: date)
        let today = calendar.startOfDay(for: now)
        let delta = calendar.dateComponents([.day], from: today, to: day).day ?? 0
        switch delta {
        case 0: return "today"
        case 1: return "tomorrow"
        case -1: return "yesterday"
        case 2...6:
            let formatter = DateFormatter()
            formatter.calendar = calendar
            formatter.dateFormat = "EEE"
            return formatter.string(from: day)
        default:
            let formatter = DateFormatter()
            formatter.calendar = calendar
            formatter.dateFormat = calendar.component(.year, from: day)
                == calendar.component(.year, from: today) ? "d MMM" : "d MMM yyyy"
            let stamp = formatter.string(from: day)
            return delta < 0 ? "\(stamp) (\(-delta)d late)" : stamp
        }
    }

    /// What a command says when it matched nothing — never an empty body, so
    /// "no results" is distinguishable from "it did not run".
    static func nothing(_ what: String) -> CLIResult {
        CLIResult(
            json: .object([("count", .int(0)), (what, .array([]))]),
            text: "Nothing to show."
        )
    }
}
