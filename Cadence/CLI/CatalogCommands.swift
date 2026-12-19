import Foundation
import GRDB

/// `cadence project …` and `cadence tag …`
enum CatalogCommands {

    // MARK: - Projects

    static var projectSpec: CommandSpec {
        CommandSpec(
            path: ["project"],
            summary: "The places work is filed.",
            discussion: """
                Unlike tags, a project is never created by naming it somewhere \
                else: `task add --project` fails on an unknown name rather than \
                inventing one, so a typo cannot put work somewhere nobody looks.
                """,
            children: [projectList, projectAdd, projectRename, projectArchive, projectRemove]
        )
    }

    static var projectList: CommandSpec {
        CommandSpec(
            path: ["project", "list"],
            summary: "List projects and how much is open in each.",
            arguments: [.flag("archived", "Include archived projects.")],
            examples: ["cadence project list --json"],
            run: { arguments, context in
                let (projects, counts) = try context.read { db in
                    (
                        try CatalogRepository.projects(db, includeArchived: arguments.flag("archived")),
                        try CatalogRepository.openCountsByProject(db)
                    )
                }
                guard !projects.isEmpty else { return Render.nothing("projects") }
                return CLIResult(
                    json: .object([
                        ("count", .int(projects.count)),
                        ("projects", .array(projects.map { project in
                            guard case .object(let pairs) = Render.project(project) else {
                                return Render.project(project)
                            }
                            return .object(pairs + [("openCount", .int(counts[project.id] ?? 0))])
                        }))
                    ]),
                    text: projects.map { project in
                        let open = counts[project.id] ?? 0
                        return "\(Resolve.short(project.id))  \(project.name)  (\(open) open"
                            + (project.isArchived ? ", archived)" : ")")
                    }.joined(separator: "\n")
                )
            }
        )
    }

    static var projectAdd: CommandSpec {
        CommandSpec(
            path: ["project", "add"],
            summary: "Make a new project.",
            arguments: [
                .positional("name", "What to call it."),
                .option("color", "hex", "Colour, e.g. #5E9EFF."),
                .option("symbol", "name", "SF Symbol shown in the sidebar.", default: "folder")
            ],
            examples: ["cadence project add Cadence --color '#5E9EFF'"],
            run: { arguments, context in
                let name = (arguments.positional(0) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                guard !name.isEmpty else { throw CLIError.usage("A project needs a name.", hint: nil) }
                let color = try colour(arguments.string("color")) ?? Palette.defaultProjectColor

                let project = try context.write { db -> Project in
                    let existing = try CatalogRepository.projects(db, includeArchived: true)
                    if let clash = existing.first(where: { $0.name.lowercased() == name.lowercased() }) {
                        throw CLIError.failure(
                            "There is already a project called '\(clash.name)'.",
                            hint: "Its id is \(Resolve.short(clash.id))."
                        )
                    }
                    return try CatalogRepository.insert(db, Project(
                        name: name,
                        colorHex: color,
                        symbolName: arguments.string("symbol") ?? "folder"
                    ))
                }
                return CLIResult(
                    json: .object([("ok", .bool(true)), ("project", Render.project(project))]),
                    text: "Added  \(Resolve.short(project.id))  \(project.name)"
                )
            }
        )
    }

    static var projectRename: CommandSpec {
        CommandSpec(
            path: ["project", "rename"],
            summary: "Rename a project, or change its colour.",
            arguments: [
                .positional("name", "The project, by name or id prefix."),
                .positional("new-name", "What to call it instead.", required: false),
                .option("color", "hex", "New colour."),
                .option("symbol", "name", "New SF Symbol.")
            ],
            examples: ["cadence project rename Cadence 'Cadence 2'"],
            run: { arguments, context in
                guard arguments.positionals.count > 1 || arguments.has("color") || arguments.has("symbol") else {
                    throw CLIError.usage("Nothing to change.", hint: arguments.spec.usageLine)
                }
                let colour = try colour(arguments.string("color"))
                let project = try context.write { db -> Project in
                    var project = try Resolve.project(db, arguments.positional(0) ?? "")
                    if let new = arguments.positional(1)?.trimmingCharacters(in: .whitespacesAndNewlines),
                       !new.isEmpty {
                        project.name = new
                    }
                    if let colour { project.colorHex = colour }
                    if let symbol = arguments.string("symbol") { project.symbolName = symbol }
                    try CatalogRepository.update(db, project)
                    return project
                }
                return CLIResult(
                    json: .object([("ok", .bool(true)), ("project", Render.project(project))]),
                    text: "Renamed  \(Resolve.short(project.id))  \(project.name)"
                )
            }
        )
    }

    static var projectArchive: CommandSpec {
        CommandSpec(
            path: ["project", "archive"],
            summary: "Put a project away without deleting it.",
            discussion: "Its tasks stay where they are; the project drops out of lists and pickers.",
            arguments: [
                .positional("name", "The project, by name or id prefix."),
                .flag("undo", "Bring it back instead.")
            ],
            examples: ["cadence project archive 'Old Thing'", "cadence project archive 'Old Thing' --undo"],
            run: { arguments, context in
                let unarchiving = arguments.flag("undo")
                let project = try context.write { db -> Project in
                    var project = try Resolve.project(db, arguments.positional(0) ?? "")
                    project.archivedAt = unarchiving ? nil : context.now
                    try CatalogRepository.update(db, project)
                    return project
                }
                return CLIResult(
                    json: .object([("ok", .bool(true)), ("project", Render.project(project))]),
                    text: (unarchiving ? "Unarchived  " : "Archived  ") + project.name
                )
            }
        )
    }

    static var projectRemove: CommandSpec {
        CommandSpec(
            path: ["project", "rm"],
            summary: "Delete a project.",
            discussion: """
                Its tasks are kept and become unfiled rather than being deleted \
                with it. A project with open work needs --force; `project \
                archive` is usually what was meant.
                """,
            arguments: [
                .positional("name", "The project, by name or id prefix."),
                .flag("force", "Delete it even though work is filed there.")
            ],
            examples: ["cadence project rm 'Old Thing'"],
            run: { arguments, context in
                let (project, orphaned) = try context.write { db -> (Project, Int) in
                    let project = try Resolve.project(db, arguments.positional(0) ?? "")
                    let total = try Int.fetchOne(
                        db, sql: "SELECT COUNT(*) FROM task WHERE projectID = ?", arguments: [project.id]
                    ) ?? 0
                    let open = try CatalogRepository.openCountsByProject(db)[project.id] ?? 0
                    if open > 0 && !arguments.flag("force") {
                        throw CLIError.failure(
                            "'\(project.name)' still has \(open) open task(s).",
                            hint: "Pass --force to unfile them, or `cadence project archive "
                                + "'\(project.name)'` to put it away and keep them together."
                        )
                    }
                    try CatalogRepository.deleteProject(db, id: project.id)
                    return (project, total)
                }
                return CLIResult(
                    json: .object([
                        ("ok", .bool(true)),
                        ("project", Render.project(project)),
                        ("tasksUnfiled", .int(orphaned))
                    ]),
                    text: "Deleted  \(project.name)"
                        + (orphaned > 0 ? "  (\(orphaned) task(s) are now unfiled)" : "")
                )
            }
        )
    }

    // MARK: - Tags

    static var tagSpec: CommandSpec {
        CommandSpec(
            path: ["tag"],
            summary: "The labels work carries.",
            discussion: """
                Tagging a task creates the tag if it is new — see `cadence task \
                tag` — so this group is for listing, tidying and deleting.
                """,
            children: [tagList, tagAdd, tagRename, tagRemove]
        )
    }

    static var tagList: CommandSpec {
        CommandSpec(
            path: ["tag", "list"],
            summary: "List tags and how many tasks carry each.",
            examples: ["cadence tag list --json"],
            run: { _, context in
                let (tags, counts) = try context.read { db in
                    (try CatalogRepository.tags(db), try CatalogRepository.usageCountsByTag(db))
                }
                guard !tags.isEmpty else { return Render.nothing("tags") }
                return CLIResult(
                    json: .object([
                        ("count", .int(tags.count)),
                        ("tags", .array(tags.map { tag in
                            guard case .object(let pairs) = Render.tag(tag) else { return Render.tag(tag) }
                            return .object(pairs + [("taskCount", .int(counts[tag.id] ?? 0))])
                        }))
                    ]),
                    text: tags.map { tag in
                        "\(Resolve.short(tag.id))  #\(tag.name)  (\(counts[tag.id] ?? 0))"
                    }.joined(separator: "\n")
                )
            }
        )
    }

    static var tagAdd: CommandSpec {
        CommandSpec(
            path: ["tag", "add"],
            summary: "Make a tag that is not on anything yet.",
            arguments: [
                .positional("name", "What to call it."),
                .option("color", "hex", "Colour, e.g. #8E8E93.")
            ],
            examples: ["cadence tag add deep --color '#BF5AF2'"],
            run: { arguments, context in
                let name = (arguments.positional(0) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                guard !name.isEmpty else { throw CLIError.usage("A tag needs a name.", hint: nil) }
                let colour = try colour(arguments.string("color"))
                let (tag, wasNew) = try context.write { db -> (Tag, Bool) in
                    let before = try CatalogRepository.tags(db)
                        .contains { $0.name.lowercased() == name.lowercased() }
                    let tag = try CatalogRepository.findOrCreateTag(db, named: name, colorHex: colour)
                    return (tag, !before)
                }
                return CLIResult(
                    json: .object([
                        ("ok", .bool(true)),
                        ("created", .bool(wasNew)),
                        ("tag", Render.tag(tag))
                    ]),
                    text: (wasNew ? "Added  " : "Already there  ") + "#\(tag.name)"
                )
            }
        )
    }

    static var tagRename: CommandSpec {
        CommandSpec(
            path: ["tag", "rename"],
            summary: "Rename a tag, or change its colour.",
            discussion: "Every task carrying it follows — a tag is one row, not a copy per task.",
            arguments: [
                .positional("name", "The tag, by name or id prefix."),
                .positional("new-name", "What to call it instead.", required: false),
                .option("color", "hex", "New colour.")
            ],
            examples: ["cadence tag rename wrk work"],
            run: { arguments, context in
                guard arguments.positionals.count > 1 || arguments.has("color") else {
                    throw CLIError.usage("Nothing to change.", hint: arguments.spec.usageLine)
                }
                let colour = try colour(arguments.string("color"))
                let tag = try context.write { db -> Tag in
                    var tag = try Resolve.tag(db, arguments.positional(0) ?? "")
                    if let new = arguments.positional(1)?.trimmingCharacters(in: .whitespacesAndNewlines),
                       !new.isEmpty {
                        if try CatalogRepository.tags(db).contains(where: {
                            $0.id != tag.id && $0.name.lowercased() == new.lowercased()
                        }) {
                            throw CLIError.failure(
                                "There is already a tag called '\(new)'.",
                                hint: "Merging two tags is not something this can do yet."
                            )
                        }
                        tag.name = new
                    }
                    if let colour { tag.colorHex = colour }
                    try CatalogRepository.update(db, tag)
                    return tag
                }
                return CLIResult(
                    json: .object([("ok", .bool(true)), ("tag", Render.tag(tag))]),
                    text: "Renamed  #\(tag.name)"
                )
            }
        )
    }

    static var tagRemove: CommandSpec {
        CommandSpec(
            path: ["tag", "rm"],
            summary: "Delete a tag everywhere.",
            discussion: """
                Every task loses it; no task is deleted. That cascade is the \
                database's, not this tool's, so it holds however the row goes.
                """,
            arguments: [.positional("name", "The tag, by name or id prefix.", repeatable: true)],
            examples: ["cadence tag rm deep"],
            run: { arguments, context in
                let removed = try context.write { db -> [(Tag, Int)] in
                    let counts = try CatalogRepository.usageCountsByTag(db)
                    return try arguments.positionals.map { name in
                        let tag = try Resolve.tag(db, name)
                        try CatalogRepository.deleteTag(db, id: tag.id)
                        return (tag, counts[tag.id] ?? 0)
                    }
                }
                return CLIResult(
                    json: .object([
                        ("ok", .bool(true)),
                        ("count", .int(removed.count)),
                        ("deleted", .array(removed.map { tag, used in
                            guard case .object(let pairs) = Render.tag(tag) else { return Render.tag(tag) }
                            return .object(pairs + [("removedFromTasks", .int(used))])
                        }))
                    ]),
                    text: removed
                        .map { "Deleted  #\($0.0.name)  (was on \($0.1) task(s))" }
                        .joined(separator: "\n")
                )
            }
        )
    }

    private static func colour(_ text: String?) throws -> String? {
        guard let text else { return nil }
        let value = text.hasPrefix("#") ? text : "#" + text
        let hex = value.dropFirst()
        guard hex.count == 6, hex.allSatisfy(\.isHexDigit) else {
            throw CLIError.usage(
                "--color wants a six-digit hex colour, got '\(text)'.",
                hint: "For example #5E9EFF. The app offers: "
                    + Palette.choices.joined(separator: ", ") + "."
            )
        }
        return value.uppercased()
    }
}
