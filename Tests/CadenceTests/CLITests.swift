import XCTest
@testable import Cadence

/// Runs the real `cadence` binary against a throwaway database.
///
/// Black box on purpose. The thing worth testing is what an agent actually
/// gets: the exit code, the JSON shape, the text of the error. Linking the
/// CLI's own types into this bundle would test the parts and leave the one
/// seam that matters — a process, its arguments and its standard streams —
/// untested.
final class CLITests: XCTestCase {

    private var folder: URL?
    private var databasePath: String!
    private var defaultsSuite: String!

    /// Where the build put the tool.
    ///
    /// Climbs out of the test bundle rather than assuming a depth: this
    /// bundle is embedded at `Cadence.app/Contents/PlugIns/`, so its own
    /// parent is three directories below the products folder the binary sits
    /// in. Hard-coding that relationship is how a test starts silently
    /// skipping itself after an unrelated packaging change.
    private static let binary: URL? = {
        #if canImport(AppKit)
        var directory = Bundle(for: CLITests.self).bundleURL
        #else
        // No bundles: the test runner is itself a file beside the tool.
        var directory = Bundle.main.bundleURL.appendingPathComponent("tests")
        #endif
        for _ in 0..<6 {
            directory = directory.deletingLastPathComponent()
            let candidate = directory.appendingPathComponent("cadence")
            if FileManager.default.isExecutableFile(atPath: candidate.path) { return candidate }
        }
        return nil
    }()

    override func setUpWithError() throws {
        // The scratch directory first: a skip thrown here still runs teardown,
        // and tearing down something that was never set up is its own crash.
        let scratch = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("cadence-cli-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        folder = scratch
        databasePath = scratch.appendingPathComponent("test.sqlite").path
        defaultsSuite = ScratchDefaults.make("dev.xiaochen.cadence.tests").name

        try XCTSkipIf(Self.binary == nil, "cadence was not built next to the test bundle")
    }

    override func tearDownWithError() throws {
        if let folder { try? FileManager.default.removeItem(at: folder) }
        if let defaultsSuite { ScratchDefaults.remove(defaultsSuite) }
    }

    // MARK: - Running

    @discardableResult
    private func run(_ arguments: String..., file: StaticString = #filePath, line: UInt = #line) -> Run {
        runArray(arguments)
    }

    private struct Run {
        var out: String
        var err: String
        var code: Int32

        /// `--json` output, parsed. Fails the assertion rather than returning
        /// nil, because every path that asks for this expects JSON and a nil
        /// would be reported as a missing key three lines later.
        func json(
            file: StaticString = #filePath,
            line: UInt = #line
        ) -> [String: Any] {
            guard let data = out.data(using: .utf8),
                  let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            else {
                XCTFail("not a JSON object: \(out)", file: file, line: line)
                return [:]
            }
            return object
        }
    }

    private func runArray(_ arguments: [String]) -> Run {
        guard let binary = Self.binary else {
            XCTFail("cadence was not built")
            return Run(out: "", err: "", code: -1)
        }
        let process = Process()
        process.executableURL = binary
        process.arguments = arguments
        var environment = ProcessInfo.processInfo.environment
        environment["CADENCE_DB"] = databasePath
        // `config set` writes to the app's real preferences. Without this a
        // test would quietly change the user's working hours.
        environment["CADENCE_DEFAULTS_SUITE"] = defaultsSuite
        process.environment = environment

        let out = Pipe()
        let err = Pipe()
        process.standardOutput = out
        process.standardError = err
        do {
            try process.run()
        } catch {
            XCTFail("could not run cadence: \(error)")
            return Run(out: "", err: "\(error)", code: -1)
        }
        let outData = out.fileHandleForReading.readDataToEndOfFile()
        let errData = err.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return Run(
            out: String(decoding: outData, as: UTF8.self),
            err: String(decoding: errData, as: UTF8.self),
            code: process.terminationStatus
        )
    }

    private func id(of run: Run) -> String {
        let task = run.json()["task"] as? [String: Any]
        return (task?["id"] as? String) ?? ""
    }

    // MARK: - Schema

    /// The one promise this tool makes to an agent: one call and it knows
    /// everything. If a command is missing here, nothing will ever call it.
    func testSchemaCoversEveryCommand() throws {
        let result = run("schema", "--json")
        XCTAssertEqual(result.code, 0)

        let commands = result.json()["commands"] as? [[String: Any]] ?? []
        let names = Set(commands.compactMap { $0["command"] as? String })

        var expected: Set<String> = [
            "cadence task add", "cadence task list", "cadence task show", "cadence task edit",
            "cadence task done", "cadence task reopen", "cadence task rm", "cadence task move",
            "cadence task tag", "cadence task untag",
            "cadence block add", "cadence block move", "cadence block resize", "cadence block rm",
            "cadence timer start", "cadence timer stop", "cadence timer stop-all",
            "cadence timer status",
            "cadence log note", "cadence log time", "cadence log list", "cadence log edit",
            "cadence log rm",
            "cadence project list", "cadence project add", "cadence project rename",
            "cadence project archive", "cadence project rm",
            "cadence tag list", "cadence tag add", "cadence tag rename", "cadence tag rm",
            "cadence agenda", "cadence free", "cadence report", "cadence sync",
            "cadence config get", "cadence config set", "cadence config keys",
            "cadence mcp", "cadence schema"
        ]
        #if !canImport(AppKit)
        expected.formUnion(["cadence serve", "cadence device add", "cadence device list", "cadence device remove"])
        #endif
        XCTAssertEqual(expected.subtracting(names), [], "missing from the schema")
        XCTAssertEqual(names.subtracting(expected), [], "in the schema but not expected here")
    }

    /// A command an agent cannot describe, it cannot use. Every one has to say
    /// what it is for, how to call it, and what each argument means.
    func testEveryCommandDocumentsItself() throws {
        let commands = run("schema", "--json").json()["commands"] as? [[String: Any]] ?? []
        XCTAssertFalse(commands.isEmpty)

        for command in commands {
            let name = command["command"] as? String ?? "?"
            XCTAssertFalse((command["summary"] as? String ?? "").isEmpty, "\(name) has no summary")
            XCTAssertFalse((command["usage"] as? String ?? "").isEmpty, "\(name) has no usage")

            for argument in command["arguments"] as? [[String: Any]] ?? [] {
                let argumentName = argument["name"] as? String ?? "?"
                XCTAssertFalse(
                    (argument["summary"] as? String ?? "").isEmpty,
                    "\(name) \(argumentName) has no summary"
                )
            }
        }
    }

    /// `schema` and `--help` are generated from the same declarations, so a
    /// command cannot document itself one way to a person and another to a
    /// model. Checked by sampling, since the help is formatted prose.
    func testHelpAndSchemaAgree() throws {
        let help = run("task", "add", "--help")
        XCTAssertEqual(help.code, 0)

        let commands = run("schema", "--command", "task add", "--json").json()["commands"]
            as? [[String: Any]] ?? []
        let add = try XCTUnwrap(commands.first)

        XCTAssertTrue(help.out.contains(try XCTUnwrap(add["summary"] as? String)))
        XCTAssertTrue(help.out.contains(try XCTUnwrap(add["usage"] as? String)))
        for argument in add["arguments"] as? [[String: Any]] ?? [] {
            let name = try XCTUnwrap(argument["name"] as? String)
            XCTAssertTrue(help.out.contains(name), "--help does not mention \(name)")
        }
    }

    /// Learning the tool must not require a database. An agent reads the
    /// schema before it has been given anything.
    func testSchemaTouchesNoDatabase() throws {
        let result = runArray(["--db", "/nonexistent/nowhere/cadence.sqlite", "schema", "--json"])
        XCTAssertEqual(result.code, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: "/nonexistent"))
    }

    // MARK: - Exit codes

    func testAMisuseExitsTwoAndAFailureExitsOne() throws {
        XCTAssertEqual(run("task", "lsit").code, 2, "unknown command is misuse")
        XCTAssertEqual(run("task", "list", "--nope").code, 2, "unknown option is misuse")
        XCTAssertEqual(run("task", "add", "x", "--priority", "urgent").code, 2, "bad value is misuse")
        XCTAssertEqual(run("task", "show", "zzzzzz").code, 1, "understood, but no such task")
        XCTAssertEqual(run("task", "list").code, 0)
    }

    /// stdout is the answer and stderr is the explanation, even in JSON mode.
    /// A caller reading only stdout then cannot mistake one for the other.
    func testErrorsGoToStandardErrorLeavingStandardOutputEmpty() throws {
        let result = run("task", "show", "zzzzzz", "--json")
        XCTAssertEqual(result.out, "")
        XCTAssertTrue(result.err.contains("\"ok\": false"))
        XCTAssertTrue(result.err.contains("\"error\""))
    }

    func testAnUnknownOptionSuggestsTheRealOne() throws {
        XCTAssertTrue(run("task", "list", "--projct", "x").err.contains("--project"))
        XCTAssertTrue(run("task", "lsit").err.contains("task list"))
    }

    // MARK: - Capture grammar

    func testTheCaptureGrammarAndExplicitFlagsAgree() throws {
        run("project", "add", "Cadence")

        let sigils = run(
            "task", "add", "Ship it #work !high ~45m",
            "--now", "2026-06-15T09:00:00Z", "--json"
        )
        let flags = run(
            "task", "add", "Ship it", "--tag", "work", "--priority", "high", "--estimate", "45m",
            "--now", "2026-06-15T09:00:00Z", "--json"
        )

        for result in [sigils, flags] {
            let task = try XCTUnwrap(result.json()["task"] as? [String: Any])
            XCTAssertEqual(task["title"] as? String, "Ship it")
            XCTAssertEqual(task["priority"] as? String, "high")
            XCTAssertEqual(task["estimateMinutes"] as? Int, 45)
            XCTAssertEqual(task["tags"] as? [String], ["work"])
        }
    }

    /// Both forms in one call is the case an agent will hit while learning:
    /// it reaches for the shorthand and then adds a flag to be sure. The flag
    /// has to be the one that counts, or "to be sure" means the opposite.
    func testAnExplicitFlagBeatsTheText() throws {
        let result = run("task", "add", "Ship it !low", "--priority", "high", "--json")
        let task = try XCTUnwrap(result.json()["task"] as? [String: Any])
        XCTAssertEqual(task["priority"] as? String, "high")
    }

    func testRawKeepsTheTextLiteral() throws {
        let result = run("task", "add", "Fix #3 in @main", "--raw", "--json")
        let task = try XCTUnwrap(result.json()["task"] as? [String: Any])
        XCTAssertEqual(task["title"] as? String, "Fix #3 in @main")
        XCTAssertEqual(task["tags"] as? [String], [])
    }

    /// A title made entirely of sigils parses to nothing. Filing an untitled
    /// task would be worse than refusing.
    func testTextThatLeavesNoTitleIsRefused() throws {
        let result = run("task", "add", "#work @nowhere", "--json")
        XCTAssertEqual(result.code, 2)
        XCTAssertTrue(result.err.contains("--raw"), "the error has to say how to get what was meant")
    }

    // MARK: - Projects are not invented

    func testAnUnknownProjectIsAnErrorThatNamesTheRealOnes() throws {
        run("project", "add", "Cadence")
        let result = run("task", "add", "Something", "--project", "Cadense")
        XCTAssertEqual(result.code, 1)
        XCTAssertTrue(result.err.contains("Cadence"), "the error has to list what does exist")
        XCTAssertEqual(run("project", "list", "--json").json()["count"] as? Int, 1,
                       "a typo must not leave a project behind")
    }

    func testAnUnknownTagIsCreated() throws {
        run("task", "add", "Something", "--tag", "brand-new")
        let tags = run("tag", "list", "--json").json()["tags"] as? [[String: Any]] ?? []
        XCTAssertEqual(tags.compactMap { $0["name"] as? String }, ["brand-new"])
    }

    // MARK: - Short ids

    func testListingByTagHasWhatTheTagIsOn() throws {
        _ = run("task", "add", "Write it", "--tag", "deep")
        _ = run("task", "add", "Something else")
        let listed = run("task", "list", "--tag", "deep").out
        XCTAssertTrue(listed.contains("Write it"), listed)
        XCTAssertFalse(listed.contains("Something else"), listed)
    }

    func testSomethingAddedAsDoneIsInTheLogbookAndTheWeek() throws {
        _ = run("task", "add", "Already did it", "--status", "done")
        for list in ["logbook", "review"] {
            XCTAssertTrue(run("task", "list", "--list", list).out.contains("Already did it"), list)
        }
    }

    func testAnyUnambiguousPrefixWorksAndAnAmbiguousOneSaysSo() throws {
        let created = run("task", "add", "Only one", "--json")
        let short = id(of: created)
        XCTAssertEqual(short.count, 8)

        XCTAssertEqual(run("task", "show", String(short.prefix(4)), "--json").code, 0)
        XCTAssertEqual(run("task", "show", short.lowercased(), "--json").code, 0,
                       "an id that has been through a model comes back lower-cased")

        let full = (created.json()["task"] as? [String: Any])?["fullId"] as? String ?? ""
        XCTAssertEqual(run("task", "show", "cadence://show?id=\(full)", "--json").code, 0,
                       "a link the app handed out has to work when pasted back")
    }

    // MARK: - The store's invariants

    /// A task has one date and at most one time block, and the date is the
    /// block's start. Scheduling something twice must replace, not accumulate.
    func testSchedulingTwiceReplacesTheBlock() throws {
        let task = id(of: run("task", "add", "Write it", "--json"))
        run("block", "add", task, "--at", "2026-06-15T09:00:00Z", "--duration", "60m")
        let second = run("block", "add", task, "--at", "2026-06-16T14:00:00Z", "--duration", "30m", "--json")

        let shown = try XCTUnwrap(second.json()["task"] as? [String: Any])
        let block = try XCTUnwrap(shown["block"] as? [String: Any])
        XCTAssertEqual(block["minutes"] as? Int, 30)
        XCTAssertEqual(block["startAt"] as? String, shown["dueAt"] as? String,
                       "the date is the block's start")
    }

    /// The help offers `2026-12-19T14:30`, and an agent believes the help. It
    /// was refused until 0.15.3: only a time with a zone on it was read.
    func testATimeWithNoZoneIsThisMacsTime() throws {
        let expected = try XCTUnwrap(Calendar.current.date(from: DateComponents(
            year: 2026, month: 6, day: 15, hour: 14, minute: 30)))
        for text in ["2026-06-15T14:30", "2026-06-15T14:30:00", "2026-06-15 14:30"] {
            let added = run("task", "add", "Write it", "--at", text, "--json")
            XCTAssertEqual(added.code, 0, "\(text): \(added.err)")
            let task = try XCTUnwrap(added.json()["task"] as? [String: Any])
            let block = try XCTUnwrap(task["block"] as? [String: Any], "\(text) is a time, so it makes a block")
            let start = try XCTUnwrap(block["startAt"] as? String)
            XCTAssertEqual(ISO8601DateFormatter().date(from: start), expected, text)
        }
        XCTAssertNotEqual(run("task", "add", "Write it", "--at", "2026-06-15T25:30", "--json").code, 0)
    }

    /// A scheduled task's estimate is its block's length — in both directions.
    func testTheEstimateAndTheBlockAreOneNumber() throws {
        let task = id(of: run("task", "add", "Write it", "--json"))
        run("block", "add", task, "--at", "2026-06-15T09:00:00Z", "--duration", "60m")

        let resized = run("block", "resize", task, "--duration", "90m", "--json")
        let afterResize = try XCTUnwrap(resized.json()["task"] as? [String: Any])
        XCTAssertEqual(afterResize["estimateMinutes"] as? Int, 90, "resizing changes the estimate")

        let edited = run("task", "edit", task, "--estimate", "45m", "--json")
        let afterEdit = try XCTUnwrap(edited.json()["task"] as? [String: Any])
        let block = try XCTUnwrap(afterEdit["block"] as? [String: Any])
        XCTAssertEqual(block["minutes"] as? Int, 45, "editing the estimate resizes the block")
    }

    /// Unscheduling keeps the day and drops the time, so the work stays on the
    /// list rather than vanishing into Anytime.
    func testUnschedulingKeepsTheDay() throws {
        let task = id(of: run("task", "add", "Write it", "--json"))
        run("block", "add", task, "--at", "2026-06-15T09:00:00Z")
        let after = run("block", "rm", task, "--json")

        let tasks = try XCTUnwrap(after.json()["tasks"] as? [[String: Any]])
        XCTAssertTrue(tasks[0]["block"] is NSNull)
        XCTAssertFalse(tasks[0]["dueAt"] is NSNull, "the day survives")
    }

    /// Timing a task must not touch its status. Promoting it to doing reads
    /// well until you notice nothing ever puts it back — and Today matches on
    /// that status, so everything ever timed would move there for good.
    func testTimingDoesNotChangeStatus() throws {
        let task = id(of: run("task", "add", "Write it", "--json"))
        let started = run("timer", "start", task, "--json")
        let shown = try XCTUnwrap(started.json()["task"] as? [String: Any])
        XCTAssertEqual(shown["status"] as? String, "todo")
    }

    /// Under a minute is discarded rather than recorded, and the command says
    /// so instead of reporting a success with nothing behind it.
    func testAnAccidentalTimerLeavesNoTrace() throws {
        let task = id(of: run("task", "add", "Write it", "--json"))
        run("timer", "start", task)
        let stopped = run("timer", "stop", task, "--json")

        XCTAssertEqual(stopped.json()["recorded"] as? Bool, false)
        XCTAssertEqual(run("log", "list", task, "--json").json()["count"] as? Int ?? 0, 0)
    }

    // MARK: - Deleting

    /// The one thing here that cannot be undone, so it has to be asked for
    /// twice when there is anything to lose.
    func testDeletingSomethingWithAHistoryNeedsForce() throws {
        let task = id(of: run("task", "add", "Write it", "--json"))
        run("log", "note", task, "got somewhere")

        let refused = run("task", "rm", task)
        XCTAssertEqual(refused.code, 1)
        XCTAssertTrue(refused.err.contains("--force"))
        XCTAssertTrue(refused.err.contains("cancelled"), "it has to offer the reversible alternative")
        XCTAssertEqual(run("task", "show", task).code, 0, "still there")

        XCTAssertEqual(run("task", "rm", task, "--force").code, 0)
        XCTAssertEqual(run("task", "show", task).code, 1)
    }

    /// Deleting a project keeps its tasks and unfiles them. Taking the work
    /// with the folder is never what was meant.
    func testDeletingAProjectKeepsItsTasks() throws {
        run("project", "add", "Temporary")
        let task = id(of: run("task", "add", "Write it", "--project", "Temporary", "--json"))

        XCTAssertEqual(run("project", "rm", "Temporary").code, 1, "open work needs --force")
        XCTAssertEqual(run("project", "rm", "Temporary", "--force").code, 0)

        let shown = try XCTUnwrap(run("task", "show", task, "--json").json()["task"] as? [String: Any])
        XCTAssertTrue(shown["project"] is NSNull)
    }

    /// Deleting a tag takes it off every task and deletes none of them. The
    /// cascade is the schema's, so this holds however the row goes.
    func testDeletingATagTakesItOffTasksWithoutDeletingThem() throws {
        let task = id(of: run("task", "add", "Write it", "--json"))
        run("task", "tag", task, "keep", "drop")

        XCTAssertEqual(run("tag", "rm", "drop").code, 0)
        let shown = try XCTUnwrap(run("task", "show", task, "--json").json()["task"] as? [String: Any])
        XCTAssertEqual(shown["tags"] as? [String], ["keep"])
    }

    // MARK: - Reading

    /// Nothing found is still a shape, with a count of zero — never an empty
    /// body, which is indistinguishable from the command not having run.
    func testAnEmptyResultIsStillAnswerShaped() throws {
        let result = run("task", "list", "--json")
        XCTAssertEqual(result.code, 0)
        XCTAssertEqual(result.json()["count"] as? Int, 0)
    }

    func testTodayCarriesOverdueWorkUnlessToldNotTo() throws {
        run("task", "add", "Late thing", "--due", "2026-06-01", "--now", "2026-06-01T09:00:00Z")

        let withOverdue = run("task", "list", "--now", "2026-06-15T09:00:00Z", "--json")
        XCTAssertEqual(withOverdue.json()["count"] as? Int, 1)

        let without = run("task", "list", "--no-overdue", "--now", "2026-06-15T09:00:00Z", "--json")
        XCTAssertEqual(without.json()["count"] as? Int, 0)
    }

    /// `--now` is what makes any of these tests mean anything tomorrow.
    func testNowIsHonoured() throws {
        let result = run(
            "task", "add", "Pay rent", "--due", "tomorrow",
            "--now", "2026-06-15T09:00:00Z", "--json"
        )
        let task = try XCTUnwrap(result.json()["task"] as? [String: Any])
        let due = try XCTUnwrap(task["dueAt"] as? String)
        XCTAssertTrue(due.hasPrefix("2026-06-16"), "got \(due)")
    }

    /// Free slots are arithmetic over what is already booked: a slot must
    /// never be offered on top of a block.
    func testFreeDoesNotOfferTimeThatIsAlreadyBooked() throws {
        let task = id(of: run("task", "add", "Booked", "--json"))
        run("block", "add", task, "--at", "2026-06-15T17:00:00Z", "--duration", "60m")

        let result = run(
            "free", "--minutes", "30m",
            "--from", "2026-06-15T16:00:00Z", "--to", "2026-06-15T23:00:00Z",
            "--now", "2026-06-15T08:00:00Z", "--json"
        )
        let slots = result.json()["slots"] as? [[String: Any]] ?? []
        XCTAssertFalse(slots.isEmpty, "there is room around a one-hour block")

        let formatter = ISO8601DateFormatter()
        let busy = DateInterval(
            start: try XCTUnwrap(formatter.date(from: "2026-06-15T17:00:00Z")),
            end: try XCTUnwrap(formatter.date(from: "2026-06-15T18:00:00Z"))
        )
        for slot in slots {
            let start = try XCTUnwrap(formatter.date(from: XCTUnwrap(slot["startAt"] as? String)))
            let end = try XCTUnwrap(formatter.date(from: XCTUnwrap(slot["endAt"] as? String)))
            XCTAssertNil(busy.intersection(with: DateInterval(start: start, end: end)).map {
                $0.duration > 0 ? $0 : nil
            } ?? nil, "offered \(start)–\(end) over a booked hour")
        }
    }

    func testReportCountsRecordedTimeNotPlannedTime() throws {
        let task = id(of: run("task", "add", "Write it", "--json"))
        run("block", "add", task, "--at", "2026-06-15T09:00:00Z", "--duration", "120m")
        run("log", "time", task,
            "--from", "2026-06-15T09:00:00Z", "--to", "2026-06-15T09:30:00Z")

        let result = run(
            "report", "--from", "2026-06-15T00:00:00Z", "--to", "2026-06-16T00:00:00Z", "--json"
        )
        XCTAssertEqual(result.json()["totalMinutes"] as? Int, 30, "the plan was two hours")
    }

    // MARK: - Settings

    func testConfigRoundTrips() throws {
        XCTAssertEqual(run("config", "set", "defaultEstimateMinutes", "45").code, 0)
        XCTAssertEqual(
            run("config", "get", "defaultEstimateMinutes", "--json")
                .json()["defaultEstimateMinutes"] as? Int,
            45
        )

        XCTAssertEqual(run("config", "set", "allowsConcurrentTimers", "no").code, 0)
        XCTAssertEqual(
            run("config", "get", "--json").json()["allowsConcurrentTimers"] as? Bool,
            false
        )
    }

    func testConfigRefusesNonsense() throws {
        XCTAssertEqual(run("config", "set", "defaultEstimateMinutes", "lunchtime").code, 2)
        XCTAssertEqual(run("config", "set", "defaultEstimateMinutes", "9999").code, 2)
        XCTAssertEqual(run("config", "set", "nonsenseKey", "1").code, 2)
    }

    /// Working hours are gone, so the caller says what hours they mean — and
    /// has to mean them on every day searched, not only the first.
    func testTimeOfDayBoundsApplyToEveryDayFreeSearches() throws {
        let result = run(
            "free", "--minutes", "30m",
            "--from", "2026-06-15T00:00:00Z", "--to", "2026-06-18T00:00:00Z",
            "--not-before", "10am", "--not-after", "12:00",
            "--now", "2026-06-15T00:00:00Z", "--limit", "40", "--json"
        )
        let slots = result.json()["slots"] as? [[String: Any]] ?? []
        XCTAssertFalse(slots.isEmpty)

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let formatter = ISO8601DateFormatter()
        var days: Set<Int> = []
        for slot in slots {
            let start = try XCTUnwrap(formatter.date(from: XCTUnwrap(slot["startAt"] as? String)))
            days.insert(calendar.component(.day, from: start))
            let hour = calendar.component(.hour, from: start)
            XCTAssertTrue((10..<12).contains(hour), "offered \(hour):00, outside 10–12")
        }
        XCTAssertGreaterThan(days.count, 1, "the bounds have to apply past day one")
    }

    func testFreeRejectsATimeItCannotRead() throws {
        let result = run(
            "free", "--minutes", "30m", "--not-before", "lunchtime",
            "--now", "2026-06-15T00:00:00Z", "--json"
        )
        XCTAssertEqual(result.code, 2)
        XCTAssertTrue(result.err.contains("not-before"), "got: \(result.err)")
    }

    func testFreeRefusesAWindowThatEndsBeforeItStarts() throws {
        let result = run(
            "free", "--minutes", "30m", "--not-before", "4pm", "--not-after", "10am",
            "--now", "2026-06-15T00:00:00Z", "--json"
        )
        XCTAssertEqual(result.code, 2)
    }

    /// `config` must not reach into window and appearance settings. They are
    /// decisions about a window, which is not an agent's to make.
    func testConfigOffersOnlyPlanningSettings() throws {
        let keys = run("config", "keys", "--json")
        XCTAssertEqual(keys.code, 0)
        guard let data = keys.out.data(using: .utf8),
              let listed = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]]
        else { return XCTFail("config keys did not return a list") }

        let names = Set(listed.compactMap { $0["key"] as? String })
        XCTAssertEqual(names, [
            "defaultEstimateMinutes", "allowsConcurrentTimers", "snapMinutes",
            "menuBarShowsOverdue"
        ])
        for forbidden in ["backgroundStyle", "backgroundOpacity", "appAppearance", "hourHeight"] {
            XCTAssertFalse(names.contains(forbidden))
        }
    }

    // MARK: - mcp

    /// Everything a program says to `cadence mcp`, a message a line, and what
    /// it says back.
    private func talk(_ messages: [Any]) throws -> [[String: Any]] {
        let process = Process()
        process.executableURL = try XCTUnwrap(Self.binary)
        process.arguments = ["mcp"]
        var environment = ProcessInfo.processInfo.environment
        environment["CADENCE_DB"] = databasePath
        environment["CADENCE_DEFAULTS_SUITE"] = defaultsSuite
        process.environment = environment
        let input = Pipe(), output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        try process.run()
        for message in messages {
            let line = try (message as? String).map { Data($0.utf8) } ?? JSONSerialization.data(withJSONObject: message)
            input.fileHandleForWriting.write(line + Data("\n".utf8))
        }
        try input.fileHandleForWriting.close()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
        return try String(decoding: data, as: UTF8.self).split(separator: "\n").map {
            try XCTUnwrap(JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any])
        }
    }

    private func call(_ tool: String, _ arguments: [String: Any] = [:]) -> [String: Any] {
        ["jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": ["name": tool, "arguments": arguments]]
    }

    private func outcome(_ reply: [String: Any]) -> (text: [String], isError: Bool) {
        let result = reply["result"] as? [String: Any] ?? [:]
        return ((result["content"] as? [[String: Any]] ?? []).compactMap { $0["text"] as? String }, result["isError"] as? Bool ?? true)
    }

    func testMCPBeginsTheOldWayAndTheNew() throws {
        let meta: [String: Any] = [
            "io.modelcontextprotocol/protocolVersion": "2026-07-28", "io.modelcontextprotocol/clientCapabilities": [String: Any]()
        ]
        let replies = try talk([
            ["jsonrpc": "2.0", "id": "a", "method": "initialize", "params": ["protocolVersion": "2025-06-18", "capabilities": [String: Any]()]] as [String: Any],
            ["jsonrpc": "2.0", "method": "notifications/initialized"],
            ["jsonrpc": "2.0", "id": 2, "method": "server/discover", "params": ["_meta": meta]] as [String: Any],
            ["jsonrpc": "2.0", "id": 3, "method": "resources/list"] as [String: Any],
            "not json",
            ["jsonrpc": "2.0", "id": 4, "method": "initialize", "params": ["protocolVersion": "1999-01-01"]] as [String: Any],
        ])
        XCTAssertEqual(replies.count, 5, "a notification is not answered")
        XCTAssertEqual(replies[0]["id"] as? String, "a")
        XCTAssertEqual((replies[0]["result"] as? [String: Any])?["protocolVersion"] as? String, "2025-06-18")
        let found = replies[1]["result"] as? [String: Any]
        XCTAssertEqual(found?["supportedVersions"] as? [String], ["2026-07-28"])
        XCTAssertEqual(found?["resultType"] as? String, "complete")
        XCTAssertEqual((replies[2]["error"] as? [String: Any])?["code"] as? Int, -32601)
        XCTAssertEqual((replies[3]["error"] as? [String: Any])?["code"] as? Int, -32700)
        XCTAssertEqual((replies[4]["result"] as? [String: Any])?["protocolVersion"] as? String, "2025-11-25")
    }

    func testMCPOffersNoWayToDeleteForGood() throws {
        let reply = try talk([["jsonrpc": "2.0", "id": 1, "method": "tools/list"] as [String: Any]])[0]
        let tools = (reply["result"] as? [String: Any])?["tools"] as? [[String: Any]] ?? []
        let names = Set(tools.compactMap { $0["name"] as? String })
        XCTAssertEqual(tools.count, 25, "a command was renamed and its tool went with it")
        XCTAssertTrue(names.isSuperset(of: ["agenda", "free", "task_add", "task_list", "task_done", "block_add"]))
        for gone in ["task_rm", "project_rm", "tag_rm", "log_rm", "config_set", "sync", "device_add", "serve", "mcp"] {
            XCTAssertFalse(names.contains(gone), gone)
        }
        for tool in tools {
            let name = tool["name"] as? String ?? "?"
            XCTAssertNotNil(tool["title"], name)
            XCTAssertNotNil((tool["annotations"] as? [String: Any])?["readOnlyHint"], name)
            // Written for a shell, and read here by something without one.
            let about = tool["description"] as? String ?? ""
            XCTAssertFalse(about.contains("--"), "\(name): \(about)")
            XCTAssertFalse(about.contains("`cadence "), "\(name): \(about)")
            for part in about.split(separator: "`", omittingEmptySubsequences: false).enumerated() where part.offset % 2 == 1 {
                let word = part.element.split(separator: " ").first.map(String.init) ?? ""
                if word.contains("_") { XCTAssertTrue(names.contains(word), "\(name) speaks of \(word), which is not here") }
            }
        }
    }

    func testMCPToolsAreTheCommands() throws {
        let made = outcome(try talk([call("task_add", [
            // A title that would be an option, a query and a new line in a shell.
            "text": "--force `rm` \n$HOME", "raw": true, "at": "2027-03-01T09:30", "estimate": 45, "tag": ["a b", "--x"]
        ])])[0])
        XCTAssertFalse(made.isError, "\(made.text)")
        let task = try XCTUnwrap((JSONSerialization.jsonObject(with: Data(made.text[0].utf8)) as? [String: Any])?["task"] as? [String: Any])
        XCTAssertEqual(task["title"] as? String, "--force `rm` \n$HOME")
        XCTAssertEqual(task["tags"] as? [String], ["--x", "a b"])
        XCTAssertNil(task["fullId"])
        // As the user would say it, and not in UTC.
        let start = try XCTUnwrap((task["block"] as? [String: Any])?["startAt"] as? String)
        XCTAssertTrue(start.hasPrefix("2027-03-01T09:30:00"), start)
        XCTAssertTrue(made.text[1].hasPrefix("Now: "), made.text[1])

        let id = try XCTUnwrap(task["id"] as? String)
        let replies = try talk([
            call("task_done", ["id": [id]]), call("task_show", ["id": id]), call("task_list", ["list": "logbook", "completed": true]),
            call("task_add", ["text": "x", "colour": "red"]), call("task_add"), call("task_edit", ["id": id, "status": "gone"]),
            call("task_rm", ["id": [id], "force": true]), call("task_add", ["text": "x", "raw": "yes"]),
        ])
        XCTAssertTrue(outcome(replies[0]).text[0].contains("\"done\""))
        XCTAssertFalse(outcome(replies[1]).isError)
        XCTAssertTrue(outcome(replies[2]).text[0].contains(id))
        XCTAssertTrue(outcome(replies[3]).text[0].contains("no argument called 'colour'"))
        for index in [3, 4, 5, 7] { XCTAssertTrue(outcome(replies[index]).isError, "\(index)") }
        XCTAssertNotNil(replies[6]["error"], "it was allowed to delete")
        XCTAssertFalse(outcome(try talk([call("task_show", ["id": id])])[0]).isError)
    }

    // MARK: - Repeating

    func testARepeatingTaskFilesTheNextOne() {
        let now = "--now=2027-01-29T10:00:00"
        let added = run("task", "add", "Check the card every month on the 1st #money", now, "--json").json()
        let task = added["task"] as? [String: Any]
        XCTAssertEqual(task?["title"] as? String, "Check the card")
        XCTAssertEqual(task?["repeat"] as? String, "every month on the 1st")
        let id = task?["id"] as? String ?? ""

        let done = run("task", "done", id, now, "--json").json()
        let next = (done["next"] as? [[String: Any]])?.first
        XCTAssertEqual(next?["title"] as? String, "Check the card")
        XCTAssertEqual(next?["tags"] as? [String], ["money"])
        XCTAssertNotEqual(next?["dueAt"] as? String, task?["dueAt"] as? String)

        let nextID = next?["id"] as? String ?? ""
        let changed = run("task", "edit", nextID, "--repeat", "2 weeks on mon", now, "--json").json()["task"] as? [String: Any]
        XCTAssertEqual(changed?["repeat"] as? String, "every 2 weeks on Monday")

        XCTAssertEqual(run("task", "edit", nextID, "--repeat", "now and then", now).code, 2)
        XCTAssertEqual(run("task", "add", "Step", "--parent", nextID, "--repeat", "daily", now).code, 2)

        run("task", "edit", nextID, "--clear-repeat", "--status", "done", now)
        let left = run("task", "list", now, "--json").json()["tasks"] as? [Any]
        XCTAssertEqual(left?.count, 0)
    }

    func testRepeatGivenAsAnOption() {
        let now = "--now=2027-01-29T10:00:00"
        func due(_ arguments: String...) -> String {
            let run = runArray(["task", "add"] + arguments + [now])
            return run.out
        }
        XCTAssertTrue(due("A", "--repeat", "monthly on the 1st").contains("due Mon"), "the first it falls on")
        XCTAssertTrue(due("B", "--repeat", "every month", "--due", "tomorrow").contains("every month on the 30th"))
        XCTAssertTrue(due("C every day", "--repeat", "every monday").contains("due Mon, every Monday"), "the option wins")
    }
}
