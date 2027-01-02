#if !canImport(AppKit)
import Foundation

/// `cadence serve` — Cadence on a machine that is always on.
///
/// The same model, the same bridge and the same page as the Mac's window, with
/// a browser where the window would be. Only offered where there is no app: on
/// a Mac the app is what serves the page, and a second process doing it would
/// be a second answer to who may come in.
enum ServeCommand {

    static var spec: CommandSpec {
        CommandSpec(
            path: ["serve"],
            summary: "Serve Cadence from this machine, for browsers and for your Macs.",
            discussion: """
                Runs until it is stopped. Every other command goes on working \
                beside it, on the same tasks, and a page that is open sees what \
                they do within a couple of seconds.

                Listens on this machine alone unless told otherwise, which is \
                what an SSH tunnel wants. With --listen network it answers on \
                every address the machine has. Either way nobody is let in \
                without having been added — see `cadence device add` — and that \
                includes somebody else with an account on this machine.

                The connection is plain HTTP, so something else has to encrypt \
                it: SSH, a VPN, or a host that puts HTTPS in front. For the \
                last of those say what the address is with --address, and only \
                ever let people in that way.
                """,
            arguments: [
                .option("port", "number", "Where to listen.", default: "\(WebSharing.defaultPort)"),
                .option("listen", "where", "Who can reach it at all.",
                        choices: ["this-machine", "network"], default: "this-machine"),
                .option("address", "https://…", "Where the internet finds it, when it is on the internet.")
            ],
            examples: ["cadence serve", "cadence serve --listen network --address https://tasks.example.com"],
            run: { arguments, context in
                let port = try arguments.port()
                let address = try arguments.string("address").map(publicAddress)
                let database = try context.database()
                let ledger = DeviceLedger(besideDatabaseAt: context.resolvedDatabaseURL.path)
                try ledger.change { $0.address = address }
                let beyond = arguments.string("listen") == "network"
                MainActor.assumeIsolated {
                    run(database: database, ledger: ledger, port: port, beyondLoopback: beyond, address: address)
                }
            }
        )
    }

    /// A browser compares this with where a page came from, letter by letter,
    /// so it has to be written the way a browser writes it.
    private static func publicAddress(_ text: String) throws -> String {
        guard let parts = URLComponents(string: text.lowercased()), parts.scheme == "https",
              let host = parts.host, !host.isEmpty, ["", "/"].contains(parts.path),
              parts.query == nil, parts.fragment == nil, parts.user == nil else {
            throw CLIError.usage("--address wants https:// and a name, such as https://tasks.example.com.", hint: nil)
        }
        return "https://\(host)" + (parts.port.map { $0 == 443 ? "" : ":\($0)" } ?? "")
    }

    /// Held for as long as the process lives.
    @MainActor private static var running: (AppModel, WebSharing)?

    @MainActor
    private static func run(
        database: AppDatabase, ledger: DeviceLedger, port: UInt16, beyondLoopback: Bool, address: String?
    ) -> Never {
        // A caller that hangs up before its answer is written would otherwise
        // end the server: see `WebServer.acceptAll`.
        signal(SIGPIPE, SIG_IGN)
        // Docker and systemd both stop things this way, and expect it to work.
        signal(SIGTERM) { _ in exit(0) }
        signal(SIGINT) { _ in exit(0) }

        let model = AppModel(database: database)
        model.undoManager = UndoManager()
        let sharing = WebSharing(
            model: model, preferences: .shared, ledger: ledger,
            port: port, listensBeyondLoopback: beyondLoopback, address: address
        )
        if let problem = sharing.problem {
            Terminal.fail(.failure(problem, hint: "Is another copy already running?"), json: false)
        }
        sharing.note = say
        running = (model, sharing)
        _ = sharing.sync

        say("Cadence \(Version.current) is listening on port \(port)"
            + (beyondLoopback ? "." : ", for this machine only."))
        if let address { say("Address: \(address)") }
        say("Time zone: \(TimeZone.current.identifier). Tasks: \(database.path)")
        if sharing.devices.isEmpty { say("No devices yet. Add one with `cadence device add`.") }

        sharing.push?.start()
        backUpDaily(database)

        // Not `dispatchMain()`, which gives the main thread away: GRDB and
        // `assumeIsolated` both ask whether this is it.
        while true { RunLoop.main.run(until: .distantFuture) }
    }

    /// A copy a day beside the database, two weeks of them. Every Mac that
    /// syncs has all of it as well; this is for the day something is deleted
    /// everywhere, which syncing does very well.
    @MainActor
    private static func backUpDaily(_ database: AppDatabase) {
        let folder = URL(fileURLWithPath: database.path).deletingLastPathComponent()
            .appendingPathComponent("Backups", isDirectory: true)
        let day = DateFormatter()
        day.locale = Locale(identifier: "en_US_POSIX")
        day.dateFormat = "yyyy-MM-dd"
        let copy = folder.appendingPathComponent("cadence-\(day.string(from: Date())).sqlite")
        do {
            let files = FileManager.default
            try files.createDirectory(at: folder, withIntermediateDirectories: true)
            if !files.fileExists(atPath: copy.path) {
                try database.writer.writeWithoutTransaction { try $0.execute(sql: "VACUUM INTO ?", arguments: [copy.path]) }
                let kept = try files.contentsOfDirectory(atPath: folder.path)
                    .filter { $0.hasPrefix("cadence-") && $0.hasSuffix(".sqlite") }.sorted()
                for old in kept.dropLast(14) { try files.removeItem(at: folder.appendingPathComponent(old)) }
            }
        } catch {
            say("Could not back up: \(error.localizedDescription)")
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 3600) { backUpDaily(database) }
    }

    /// Straight out, rather than when a buffer fills: this is read in a log.
    private static func say(_ line: String) {
        FileHandle.standardOutput.write(Data((line + "\n").utf8))
    }
}

/// `cadence device …` — Settings › Devices, for a machine with no settings.
enum DeviceCommands {

    static var spec: CommandSpec {
        CommandSpec(
            path: ["device"],
            summary: "Say which devices may open the Cadence served from here.",
            discussion: """
                There is no password. A device is given a code once, and is \
                known from then on. What is kept is a list with a name beside \
                each, so losing an iPad is one `cadence device remove`.
                """,
            children: [add, list, remove]
        )
    }

    private static func ledger(_ context: CLIContext) -> DeviceLedger {
        DeviceLedger(besideDatabaseAt: context.resolvedDatabaseURL.path)
    }

    private static var add: CommandSpec {
        CommandSpec(
            path: ["device", "add"],
            summary: "Print a code that lets one more device in.",
            discussion: """
                Good for one device, and replaces any code still waiting. Open \
                a link on the device, or open the server's address there and \
                type the six digits. A code made to last longer than ten \
                minutes has no digits: six of them can be guessed, given time.
                """,
            arguments: [
                .option("minutes", "number", "How long the code works.", default: "10"),
                .option("host", "name", "What the device calls this server, for the link, if not its address."),
                .option("port", "number", "Where `cadence serve` listens.", default: "\(WebSharing.defaultPort)")
            ],
            examples: ["cadence device add", "cadence device add --host cadence --minutes 60"],
            run: { arguments, context in
                guard let minutes = Double(arguments.string("minutes") ?? "10"), (1...1440).contains(minutes) else {
                    throw CLIError.usage("--minutes wants a number from 1 to 1440.", hint: nil)
                }
                let port = try arguments.port()
                _ = try context.database()
                let pairing = DeviceLedger.Pairing.make(lasting: minutes * 60)
                let address = try ledger(context).change { $0.pairing = pairing; return $0.address }

                let named = arguments.string("host").map { ["http://\($0):\(port)"] }
                let places = named ?? address.map { [$0] } ?? LocalAddresses.all().map { "http://\($0.host):\(port)" }
                let links = places.map { "\($0)/pair#\(pairing.secret)" }
                var text = pairing.digits.map { ["Code: \($0.prefix(3)) \($0.suffix(3))"] } ?? []
                text += links.isEmpty ? [] : ["Or open one of these on the device:"] + links.map { "  " + $0 }
                text.append("Works for \(Int(minutes)) minutes, for one device.")
                return CLIResult(
                    json: .object([
                        ("digits", .of(pairing.digits)), ("secret", .string(pairing.secret)),
                        ("links", .array(links.map { .string($0) })), ("expires", .of(pairing.expires))
                    ]),
                    text: text.joined(separator: "\n")
                )
            }
        )
    }

    private static var list: CommandSpec {
        CommandSpec(
            path: ["device", "list"],
            summary: "List the devices that have been added, the AIs and the widgets.",
            examples: ["cadence device list --json"],
            run: { _, context in
                let contents = ledger(context).read()
                let devices = contents.devices, agents = contents.agents ?? [], widgets = contents.widgets ?? []
                guard !devices.isEmpty || !agents.isEmpty else { return Render.nothing("devices") }
                return CLIResult(
                    json: .object([
                        ("count", .int(devices.count)),
                        ("devices", .array(devices.map {
                            .object([
                                ("id", .string($0.id)), ("name", .string($0.name)),
                                ("added", .of($0.added)), ("lastSeen", .of($0.lastSeen))
                            ])
                        })),
                        ("agents", .array(agents.map {
                            .object([
                                ("id", .string($0.id)), ("name", .string($0.name)),
                                ("added", .of($0.added)), ("lastSeen", .of($0.lastSeen))
                            ])
                        })),
                        ("widgets", .array(widgets.map {
                            .object([
                                ("id", .string($0.id)), ("name", .string($0.name)), ("device", .string($0.device)),
                                ("added", .of($0.added)), ("lastSeen", .of($0.lastSeen))
                            ])
                        }))
                    ]),
                    text: (devices.map {
                        "\(Resolve.short($0.id))  \($0.name)  last seen \(ISO.string($0.lastSeen))"
                    } + agents.map {
                        "\(Resolve.short($0.id))  \($0.name) (an AI)  last seen \(ISO.string($0.lastSeen))"
                    } + widgets.map {
                        "\(Resolve.short($0.id))  \($0.name) (a widget)  last seen \(ISO.string($0.lastSeen))"
                    }).joined(separator: "\n")
                )
            }
        )
    }

    private static var remove: CommandSpec {
        CommandSpec(
            path: ["device", "remove"],
            summary: "Stop letting a device, an AI or a widget in. Takes effect on its next request.",
            arguments: [.positional("device", "Its id, any part of the id that is only its own, or its exact name.")],
            examples: ["cadence device remove 3F2A91C0"],
            run: { arguments, context in
                let wanted = arguments.positionals[0]
                let found: [(id: String, name: String)] = try ledger(context).change { contents in
                    let everybody = contents.devices.map { ($0.id, $0.name) } + (contents.agents ?? []).map { ($0.id, $0.name) }
                        + (contents.widgets ?? []).map { ($0.id, $0.name) }
                    let found = everybody.filter { $0.1 == wanted || $0.0.lowercased().hasPrefix(wanted.lowercased()) }
                    if found.count == 1 {
                        contents.devices.removeAll { $0.id == found[0].0 }
                        contents.agents?.removeAll { $0.id == found[0].0 }
                        contents.widgets?.removeAll { $0.id == found[0].0 || $0.device == found[0].0 }
                    }
                    return found
                }
                guard let device = found.first else {
                    throw CLIError.failure("No device matches '\(wanted)'.", hint: "`cadence device list` has them all.")
                }
                guard found.count == 1 else {
                    throw CLIError.failure("'\(wanted)' is \(found.count) devices.", hint: "Use the id instead.")
                }
                return .message("Removed \(device.name).", [("id", .string(device.id))])
            }
        )
    }
}

private extension Invocation {
    func port() throws -> UInt16 {
        guard let port = UInt16(string("port") ?? "\(WebSharing.defaultPort)"), port > 0 else {
            throw CLIError.usage("--port wants a number from 1 to 65535.", hint: nil)
        }
        return port
    }
}
#endif
