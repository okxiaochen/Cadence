#if os(macOS)
import AppKit
import Foundation
import GRDB
import Network
import Observation

/// Keeps this Mac's tasks and a server's the same.
///
/// Off unless somebody asked for it, and nothing else in the app knows whether
/// it is on: the tasks are always in this Mac's own database, which is what
/// the window, the menu bar, Reminders and the `cadence` command read and
/// write. That is why they go on working on a train, why there is nothing to
/// move back when a server is given up, and why a slow server is not a slow
/// window.
@MainActor
@Observable
final class SyncEngine {

    enum Status: Equatable {
        case off
        case syncing
        case upToDate(Date)
        /// It could not be reached. It is tried again by itself.
        case unreachable(String)
        /// It answered, and the answer was no. Trying again would not help.
        case refused(String)
    }

    private struct Link: Codable, Equatable {
        var server: String
        var token: String
    }

    struct Failure: LocalizedError { var errorDescription: String? }

    private(set) var status = Status.off
    /// Rows changed here that the server has not been told of.
    private(set) var waiting = 0
    var server: String? { link?.server }

    private var link: Link?
    @ObservationIgnored private let model: AppModel
    @ObservationIgnored private let file: URL
    @ObservationIgnored private var watching: AnyDatabaseCancellable?
    @ObservationIgnored private var exchanging: Task<Void, Never>?
    @ObservationIgnored private var listening: Task<Void, Never>?
    @ObservationIgnored private var retry: Task<Void, Never>?
    @ObservationIgnored private var again = false
    @ObservationIgnored private var failures = 0
    @ObservationIgnored private let network = NWPathMonitor()
    @ObservationIgnored private var observers: [any NSObjectProtocol] = []

    /// Its own session, with no cookies but the one it is given and no cache:
    /// this is two programs talking, not somebody browsing.
    @ObservationIgnored private let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.urlCache = nil
        // The server keeps a listener for 25 seconds. A little over that is as
        // soon as silence means anything, and a machine that lost its power
        // says nothing else.
        configuration.timeoutIntervalForRequest = 30
        configuration.waitsForConnectivity = false
        return URLSession(configuration: configuration)
    }()

    init(model: AppModel) {
        self.model = model
        // Beside the database, so a scratch run has a server of its own or none.
        let path = model.database.path
        file = URL(fileURLWithPath: path.isEmpty ? NSTemporaryDirectory() + "none" : path)
            .deletingLastPathComponent().appendingPathComponent("server.json")
        guard !path.isEmpty else { return }
        link = (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(Link.self, from: $0) }

        model.onExternalChange.append { [weak self] in self?.watch() }
        network.pathUpdateHandler = { [weak self] path in
            guard path.status == .satisfied else { return }
            Task { @MainActor in self?.cameBack() }
        }
        network.start(queue: .main)
        observers.append(NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in MainActor.assumeIsolated { self?.cameBack() } })

        if link != nil { begin() }
    }

    // MARK: - Joining and leaving

    /// Adds this Mac to a server the way any device is added: with a code.
    ///
    /// `address` is what `cadence device add` prints — a link with the code in
    /// it — or just where the server is, with the six digits given apart.
    func join(address: String, digits: String) async throws {
        let (server, code) = try Self.read(address: address, digits: digits)
        var request = URLRequest(url: URL(string: server + "/pair")!)
        request.httpMethod = "POST"
        request.timeoutInterval = 15
        request.setValue(server, forHTTPHeaderField: "Origin")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "code": code, "name": Host.current().localizedName ?? "Mac",
        ])
        let (data, response) = try await session.data(for: request)
        let reply = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        guard let http = response as? HTTPURLResponse, reply?["ok"] as? Bool == true,
              let cookie = http.value(forHTTPHeaderField: "Set-Cookie"),
              let token = cookie.split(separator: ";").first?.split(separator: "=", maxSplits: 1).last
        else {
            throw Failure(errorDescription: reply?["error"] as? String ?? "That address answered, but not as Cadence.")
        }

        // Two sets of tasks are about to become one. If that turns out not to
        // be what was wanted, this is the way back.
        if !AppDatabase.isScratch { try DatabaseBackup.snapshot(model.database, reason: "before-server") }
        let link = Link(server: server, token: String(token))
        try save(link)
        self.link = link
        begin()
    }

    /// The tasks stay, all of them: they were always here.
    func leave() {
        stop()
        link = nil
        try? FileManager.default.removeItem(at: file)
        try? model.database.writer.write(SyncExchange.leave)
        waiting = 0
        status = .off
    }

    func syncNow() {
        guard link != nil else { return }
        failures = 0
        listen()
        exchange()
    }

    // MARK: - The server's devices

    /// Who else is on the server, for Settings › Devices.
    func devices() async throws -> WebSharing.Listing {
        try JSONDecoder().decode(WebSharing.Listing.self, from: try await manage("/api/devices"))
    }

    /// A code that lets one more device onto the server, and where to take it.
    func offerDevice() async throws -> (pairing: WebSharing.Pairing, link: String, open: String) {
        let place = try await devices().address ?? server ?? ""
        let pairing = try JSONDecoder().decode(WebSharing.Pairing.self, from: try await manage("/api/devices/add", [:]))
        return (pairing, "\(place)/pair#\(pairing.secret)", place.replacingOccurrences(of: "https://", with: ""))
    }

    func cancelOffer() async throws { _ = try await manage("/api/devices/cancel", [:]) }
    func removeDevice(_ id: String) async throws { _ = try await manage("/api/devices/remove", ["id": id]) }

    private func manage(_ path: String, _ body: [String: String]? = nil) async throws -> Data {
        guard let link else { throw Failure(errorDescription: "This Mac does not use a server.") }
        do {
            return try await Self.ask(session, link, path, body: body.map { try JSONEncoder().encode($0) })
        } catch is NotThere {
            throw Failure(errorDescription: "The server runs an older Cadence. Update it to add devices from here.")
        }
    }

    private struct NotThere: Error {}

    static func read(address: String, digits: String) throws -> (server: String, code: String) {
        var text = address.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.contains("://") { text = "http://" + text }
        guard let parts = URLComponents(string: text), let host = parts.host, !host.isEmpty,
              parts.scheme == "http" || parts.scheme == "https" else {
            throw Failure(errorDescription: "That is not an address. It looks like http://cadence:8790.")
        }
        let port = parts.port.map { ":\($0)" } ?? (parts.scheme == "https" ? "" : ":\(WebSharing.defaultPort)")
        let typed = digits.filter(\.isNumber)
        let code = parts.fragment.flatMap { $0.isEmpty ? nil : $0 } ?? typed
        guard !code.isEmpty else {
            throw Failure(errorDescription: "It needs a code too. `cadence device add` on the server prints one.")
        }
        let named = host.contains(":") && !host.hasPrefix("[") ? "[\(host)]" : host
        return ("\(parts.scheme!)://\(named)\(port)", code)
    }

    private func save(_ link: Link) throws {
        let data = try JSONEncoder().encode(link)
        // Whoever holds this is let in, so nobody else on this Mac may read it.
        try? FileManager.default.removeItem(at: file)
        guard FileManager.default.createFile(atPath: file.path, contents: data, attributes: [.posixPermissions: 0o600])
        else { throw CocoaError(.fileWriteUnknown) }
    }

    // MARK: - Going round

    private func begin() {
        status = .syncing
        watch()
        syncNow()
    }

    private func stop() {
        exchanging?.cancel(); listening?.cancel(); retry?.cancel()
        exchanging = nil; listening = nil; retry = nil
        watching = nil
        again = false
    }

    private func cameBack() {
        guard case .unreachable = status else { return }
        syncNow()
    }

    /// Anything written here, by whatever wrote it.
    private func watch() {
        guard link != nil else { return }
        watching = ValueObservation.tracking(SyncExchange.waiting).removeDuplicates().start(
            in: model.database.writer,
            onError: { _ in },
            onChange: { [weak self] count in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.waiting = count
                    if count > 0 { self.exchange() }
                }
            }
        )
    }

    private func exchange() {
        guard let link else { return }
        guard exchanging == nil else { again = true; return }
        if case .refused = status {} else { status = .syncing }
        let writer = model.database.writer, session = session
        let person = Self.person
        exchanging = Task { [weak self] in
            // A drag is several writes, and one thing to say.
            try? await Task.sleep(for: .milliseconds(150))
            let result = await Result { try await Self.rounds(writer, session, link, person) }
            guard !Task.isCancelled, let self else { return }
            self.exchanging = nil
            self.finished(result)
        }
    }

    private func finished(_ result: Result<Bool, any Error>) {
        switch result {
        case .success(let tookSomething):
            failures = 0
            status = .upToDate(Date())
            listen()
            // What arrived belongs in this Mac's calendar and reminders too.
            if tookSomething { model.scheduleCalendarPublish() }
            if again { again = false; exchange() }
        case .failure(let failure as Failure):
            listening?.cancel(); listening = nil
            status = .refused(failure.errorDescription ?? "The server said no.")
        case .failure(let error):
            again = false
            listening?.cancel(); listening = nil
            status = .unreachable(error.localizedDescription)
            failures += 1
            let wait = min(60, 5 * failures)
            retry?.cancel()
            retry = Task { [weak self] in
                try? await Task.sleep(for: .seconds(wait))
                guard !Task.isCancelled else { return }
                self?.listen()
                self?.exchange()
            }
        }
    }

    /// Back and forth until neither side has anything to add. True if any of
    /// it was news here.
    private nonisolated static func rounds(
        _ writer: any DatabaseWriter, _ session: URLSession, _ link: Link, _ person: SyncExchange.Person
    ) async throws -> Bool {
        var tookSomething = false
        for _ in 0..<8 {
            let (body, upTo) = try SyncExchange.compose(in: writer, person: person)
            let data = try await ask(session, link, "/api/sync", body: JSONEncoder().encode(body))
            let answer = try JSONDecoder().decode(SyncExchange.Response.self, from: data)
            // Given up on while the answer was on its way.
            try Task.checkCancellation()
            tookSomething = tookSomething || !answer.changes.isEmpty
            if try SyncExchange.settle(answer, upTo: upTo, in: writer) { break }
        }
        return tookSomething
    }

    private nonisolated static func ask(
        _ session: URLSession, _ link: Link, _ path: String, body: Data? = nil
    ) async throws -> Data {
        var request = URLRequest(url: URL(string: link.server + path)!)
        request.setValue("\(WebSharing.cookieName)=\(link.token)", forHTTPHeaderField: "Cookie")
        if let body {
            request.httpMethod = "POST"
            request.httpBody = body
            // Nothing holds this one: an answer is due at once.
            request.timeoutInterval = 15
            request.setValue(link.server, forHTTPHeaderField: "Origin")
        }
        let (data, response) = try await session.data(for: request)
        switch (response as? HTTPURLResponse)?.statusCode ?? 0 {
        case 200: return data
        case 401: throw Failure(errorDescription: "This Mac has been removed from the server.")
        case 404 where path.hasPrefix("/api/devices"): throw NotThere()
        case 500...: throw URLError(.badServerResponse)
        default:
            let reply = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            throw Failure(errorDescription: reply?["error"] as? String ?? "That address answered, but not as Cadence.")
        }
    }

    /// Waits on the server to say that something has changed, so that what an
    /// iPad does is on this Mac at once and nobody asks every few seconds.
    private func listen() {
        guard let link, listening == nil else { return }
        let writer = model.database.writer, session = session
        listening = Task { [weak self] in
            while !Task.isCancelled {
                do {
                    let place = try await writer.read { try SyncLog.place($0) }
                    let data = try await Self.ask(session, link, "/api/sync?after=\(place.pulled)")
                    struct Answer: Decodable { var seq: Int64 }
                    // Thrown, not returned from: leaving here quietly would leave
                    // `listening` set and nobody listening.
                    let answer = try JSONDecoder().decode(Answer.self, from: data)
                    guard !Task.isCancelled else { return }
                    if answer.seq != place.pulled {
                        self?.exchange()
                        // The exchange moves the place this asks from.
                        try await Task.sleep(for: .milliseconds(600))
                    }
                } catch {
                    guard !Task.isCancelled else { return }
                    // Whatever is wrong, the exchange will meet it as well and
                    // is the one that says so and tries again. Not at once: a
                    // server that will exchange but not be listened to would
                    // have the two starting each other for ever.
                    try? await Task.sleep(for: .seconds(2))
                    guard !Task.isCancelled else { return }
                    self?.listening = nil
                    self?.exchange()
                    return
                }
            }
        }
    }

    private static var person: SyncExchange.Person {
        let accent = NSColor.controlAccentColor.usingColorSpace(.sRGB).map {
            String(format: "#%02X%02X%02X", Int(($0.redComponent * 255).rounded()),
                   Int(($0.greenComponent * 255).rounded()), Int(($0.blueComponent * 255).rounded()))
        }
        return .init(timeZone: TimeZone.current.identifier, locale: Locale.current.identifier, accent: accent)
    }
}

private extension Result where Failure == any Error {
    init(_ work: () async throws -> Success) async {
        do { self = .success(try await work()) } catch { self = .failure(error) }
    }
}
#endif
