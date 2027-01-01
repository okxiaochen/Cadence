import Foundation
import GRDB

/// Turning what somebody typed into something in the database.
enum Resolve {

    /// How many characters of an id the CLI prints.
    ///
    /// A UUID is 36 characters and an agent copying one between calls has 36
    /// chances to truncate or transpose it. Eight is git's answer to the same
    /// problem and the same arithmetic applies: a collision needs two ids
    /// sharing 32 bits, and a prefix that *is* ambiguous says so rather than
    /// guessing.
    static let shortIDLength = 8

    static func short(_ id: String) -> String { String(id.prefix(shortIDLength)) }

    // MARK: - Tasks

    /// Finds the one task whose id starts with `prefix`.
    ///
    /// Also accepts a full `cadence://show?id=…` URL, because that is what the
    /// app hands out and pasting it back should work.
    static func task(_ db: Database, _ prefix: String) throws -> Todo {
        let needle = normalise(prefix)
        guard !needle.isEmpty else {
            throw CLIError.usage("Empty task id.", hint: nil)
        }

        // `LIKE` is what makes this case-insensitive: `UUID().uuidString` is
        // upper case, and an id that has been through a model, a log or a URL
        // comes back in whichever case that touched it last. Matching case
        // only would fail on an id the tool itself printed.
        let matches = try Todo.fetchAll(
            db,
            sql: "SELECT * FROM task WHERE id LIKE ? ORDER BY createdAt LIMIT 10",
            arguments: [needle + "%"]
        )

        switch matches.count {
        case 1: return matches[0]
        case 0:
            throw CLIError.failure(
                "No task starts with '\(prefix)'.",
                hint: "Run `cadence task list --list upcoming` or `--list anytime` to see what is there."
            )
        default:
            let listed = matches.prefix(5).map { "  \(short($0.id))  \($0.title)" }.joined(separator: "\n")
            throw CLIError.failure(
                "'\(prefix)' matches \(matches.count) tasks.",
                hint: "Give more characters:\n" + listed
            )
        }
    }

    static func tasks(_ db: Database, _ prefixes: [String]) throws -> [Todo] {
        try prefixes.map { try task(db, $0) }
    }

    /// A progress entry by id prefix.
    static func entry(_ db: Database, _ prefix: String) throws -> ProgressEntry {
        let needle = normalise(prefix)
        let matches = try ProgressEntry.fetchAll(
            db,
            sql: "SELECT * FROM progress_entry WHERE id LIKE ? ORDER BY startedAt LIMIT 10",
            arguments: [needle + "%"]
        )
        switch matches.count {
        case 1: return matches[0]
        case 0:
            throw CLIError.failure(
                "No log entry starts with '\(prefix)'.",
                hint: "Run `cadence log list <task>` to see the ids."
            )
        default:
            throw CLIError.failure(
                "'\(prefix)' matches \(matches.count) log entries.",
                hint: "Give more characters."
            )
        }
    }

    // MARK: - Catalog

    /// A project by name (case-insensitive) or id prefix.
    ///
    /// Deliberately does **not** create one that is missing, which is the one
    /// place this differs from tags. A tag is a label and a new one costs
    /// nothing; a project is a place, and silently inventing "Cadenece" from a
    /// typo puts work somewhere its owner will never look. The error names
    /// every project that does exist, so the correction takes one more call
    /// rather than a round trip through the app.
    static func project(_ db: Database, _ name: String) throws -> Project {
        let needle = normalise(name)
        let all = try CatalogRepository.projects(db, includeArchived: true)

        if let exact = all.first(where: { $0.name.lowercased() == needle }) { return exact }
        if let byID = all.first(where: { $0.id == needle || $0.id.hasPrefix(needle) }) { return byID }

        let partial = all.filter { $0.name.lowercased().contains(needle) }
        if partial.count == 1 { return partial[0] }

        let known = all.isEmpty
            ? "There are no projects yet. Make one with `cadence project add <name>`."
            : "Known projects: " + all.map(\.name).sorted().joined(separator: ", ")
        if partial.count > 1 {
            throw CLIError.failure(
                "'\(name)' matches \(partial.count) projects.",
                hint: "Did you mean one of: " + partial.map(\.name).joined(separator: ", ") + "?"
            )
        }
        throw CLIError.failure("No project called '\(name)'.", hint: known)
    }

    /// A tag by name or id prefix, for reading. Adding a tag to a task creates
    /// it if needed — see `CatalogRepository.findOrCreateTag`.
    static func tag(_ db: Database, _ name: String) throws -> Tag {
        let needle = normalise(name)
        let all = try CatalogRepository.tags(db)
        if let exact = all.first(where: { $0.name.lowercased() == needle }) { return exact }
        if let byID = all.first(where: { $0.id == needle || $0.id.hasPrefix(needle) }) { return byID }
        let partial = all.filter { $0.name.lowercased().contains(needle) }
        if partial.count == 1 { return partial[0] }
        throw CLIError.failure(
            "No tag called '\(name)'.",
            hint: all.isEmpty
                ? "There are no tags yet."
                : "Known tags: " + all.map(\.name).sorted().joined(separator: ", ")
        )
    }

    private static func normalise(_ text: String) -> String {
        var value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // `cadence://show?id=<uuid>` — what the app's links and the Reminders
        // mirror both carry.
        if let range = value.range(of: "id=") { value = String(value[range.upperBound...]) }
        if let ampersand = value.firstIndex(of: "&") { value = String(value[..<ampersand]) }
        return value.lowercased()
    }
}
