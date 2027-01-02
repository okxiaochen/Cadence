import Foundation
import GRDB
#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif

/// Notifications on a device that has the page on its Home Screen, from a
/// server: what the Mac says when something with a time is about to start.
///
/// The server sends them, and not a Mac, because being told at two o'clock must
/// not depend on a laptop being open. Nothing is scheduled ahead: every few
/// seconds it looks at what has just come due. A task moved a minute ago is
/// then right without anything having had to be taken back.
///
/// It goes by way of whoever made the browser (Apple, for an iPhone), sealed for
/// that one device (RFC 8291), so what they carry is not something they can read.
///
/// A device that asked for these has given an address to post to. That belongs
/// to the device, and goes when it is removed.
@MainActor
final class PushAccess {
    typealias Subscription = DeviceLedger.Subscription

    /// As the Mac has it until somebody says otherwise (`NotificationService`).
    static let leadMinutes = 5
    /// How far back a server looks when it starts, for what came due while it
    /// was being replaced. Longer, and it would be telling people what they know.
    static let missed: TimeInterval = 180
    private static let every: TimeInterval = 5

    struct Message: Codable, Equatable {
        var title: String
        var body: String
        var task: String?
        /// The same notification, if it arrives twice.
        var tag: String
    }

    enum Outcome: Equatable { case delivered, gone, refused, unreachable }
    struct Request: Sendable {
        var url: URL
        var headers: [String: String]
        var body: Data
    }
    typealias Post = @Sendable (Request) async -> Outcome

    private let ledger: DeviceLedger
    private let database: AppDatabase
    private let now: () -> Date
    private let post: Post
    private var lookedUntil: Date
    private var isRunning = false
    var note: (String) -> Void = { _ in }

    init(
        ledger: DeviceLedger, database: AppDatabase, now: @escaping () -> Date = Date.init,
        post: @escaping Post = PushAccess.overTheNetwork
    ) {
        self.ledger = ledger
        self.database = database
        self.now = now
        self.post = post
        lookedUntil = now().addingTimeInterval(-Self.missed)
    }

    // MARK: - Who wants them

    private static func alive(_ contents: DeviceLedger.Contents) -> [Subscription] {
        let devices = Set(contents.devices.map(\.id))
        return (contents.push?.subscriptions ?? []).filter { devices.contains($0.device) }
    }

    var subscriptions: [Subscription] { Self.alive(ledger.read()) }

    /// What the page is told: the key a browser wants before it will give out
    /// an address, and the address this device gave, if it did.
    struct Status: Encodable, Equatable {
        var key: String
        var endpoint: String?
    }

    func status(for device: DeviceLedger.Device) throws -> Status {
        Status(
            key: Self.encode(try signingKey().publicKey.x963Representation),
            endpoint: subscriptions.first { $0.device == device.id }?.endpoint
        )
    }

    /// False for something no browser would have said.
    func subscribe(_ device: DeviceLedger.Device, endpoint: String, key: String, secret: String) throws -> Bool {
        guard endpoint.utf8.count <= 2048, let url = URL(string: endpoint), Self.isPushService(url),
              let point = Self.decode(key), (try? P256.KeyAgreement.PublicKey(x963Representation: point)) != nil,
              Self.decode(secret)?.count == 16
        else { return false }
        _ = try signingKey()
        return try ledger.change { contents in
            guard contents.devices.contains(where: { $0.id == device.id }) else { return false }
            let others = Self.alive(contents).filter { $0.device != device.id && $0.endpoint != endpoint }
            contents.push?.subscriptions = others
                + [Subscription(device: device.id, endpoint: endpoint, key: key, secret: secret, added: now())]
            return true
        }
    }

    func unsubscribe(_ device: String) {
        try? ledger.change { $0.push?.subscriptions.removeAll { $0.device == device } }
    }

    /// The server posts to wherever it is told, and it is told by a page. So
    /// only to those who make browsers: otherwise a device that is in could
    /// have it knock on doors inside the network it is on.
    nonisolated static func isPushService(_ url: URL) -> Bool {
        // For a check, which has no phone to send to.
        if let also = ProcessInfo.processInfo.environment["CADENCE_PUSH_ALSO"], !also.isEmpty,
           url.absoluteString.hasPrefix(also + "/") { return true }
        guard url.scheme == "https", url.port == nil || url.port == 443, url.user == nil, url.password == nil,
              let host = url.host?.lowercased() else { return false }
        return ["fcm.googleapis.com", "updates.push.services.mozilla.com"].contains(host)
            || [".push.apple.com", ".push.services.mozilla.com", ".notify.windows.com"].contains { host.hasSuffix($0) }
    }

    /// Made the first time somebody asks, and kept: a browser gives an address
    /// out to one key, and with another every device would have to ask again.
    private func signingKey() throws -> P256.Signing.PrivateKey {
        if let key = try Self.key(in: ledger.read()) { return key }
        return try ledger.change { contents -> Result<P256.Signing.PrivateKey, any Error> in
            Result {
                if let key = try Self.key(in: contents) { return key }
                let key = P256.Signing.PrivateKey()
                contents.push = .init(key: key.rawRepresentation.base64EncodedString())
                return key
            }
        }.get()
    }

    private static func key(in contents: DeviceLedger.Contents) throws -> P256.Signing.PrivateKey? {
        guard let text = contents.push?.key, let raw = Data(base64Encoded: text) else { return nil }
        return try P256.Signing.PrivateKey(rawRepresentation: raw)
    }

    // MARK: - When

    func start() {
        guard !isRunning else { return }
        isRunning = true
        tick()
    }

    private func tick() {
        look()
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.every) { [weak self] in self?.tick() }
    }

    /// Sends what has come due since the last look.
    @discardableResult
    func look() -> Task<Void, Never>? {
        let until = now()
        // A clock put back is not a reason to say it all again.
        guard until > lookedUntil else { return nil }
        // Slept through, as a laptop running this in Docker does.
        let from = max(lookedUntil, until.addingTimeInterval(-Self.missed))
        let contents = ledger.read()
        let wanting = Self.alive(contents)
        guard !wanting.isEmpty else { lookedUntil = until; return nil }
        // Not moved on if the tasks could not be read: the next look has them.
        guard let due = try? due(after: from, until: until) else { return nil }
        lookedUntil = until

        let said = Set(contents.push?.said ?? [])
        let fresh = due.filter { !said.contains($0.tag) }
        guard !fresh.isEmpty else { return nil }
        // Written down before they are sent. One that is lost is better than a
        // server that starts again and again, and says it each time.
        try? ledger.change { contents in
            let before = contents.push?.said ?? []
            contents.push?.said = Array((before + fresh.map(\.tag)).suffix(100))
        }
        return Task { for message in fresh { await send(message, to: wanting) } }
    }

    /// What should be said about the tasks between two moments. Only what has an
    /// hour: a day has no moment to be told at.
    func due(after from: Date, until: Date) throws -> [Message] {
        let lead = TimeInterval(Self.leadMinutes * 60)
        let found = try database.writer.read { db -> [(TimeBlock, Todo)] in
            try TimeBlock
                .filter(Column("isAllDay") == false && Column("startAt") > from && Column("startAt") <= until.addingTimeInterval(lead))
                .order(Column("startAt"), Column("id"))
                .fetchAll(db)
                .compactMap { block in try TodoRepository.fetch(db, id: block.taskID).map { (block, $0) } }
        }
        return found.filter { $0.1.status.isOpen }.compactMap { block, todo in
            let title = String(todo.title.prefix(200)), moment = Int(block.startAt.timeIntervalSince1970)
            if block.startAt <= until {
                return Message(title: title, body: "Now until \(Format.time(block.endAt))", task: todo.id, tag: "start-\(block.id)-\(moment)")
            }
            guard block.startAt.addingTimeInterval(-lead) > from else { return nil }
            return Message(
                title: "Up next: \(title)", body: "Starts at \(Format.time(block.startAt))", task: todo.id, tag: "lead-\(block.id)-\(moment)"
            )
        }
    }

    // MARK: - Sending

    /// So that whoever turned them on sees one there and then, and not at some
    /// point tomorrow or never.
    func greet(_ device: DeviceLedger.Device) -> Task<Void, Never> {
        let wanting = subscriptions.filter { $0.device == device.id }
        let message = Message(
            title: "Notifications are on", body: "You will hear when something with a time is about to start, and when it does.",
            task: nil, tag: "hello"
        )
        return Task { await send(message, to: wanting) }
    }

    private func send(_ message: Message, to wanting: [Subscription]) async {
        guard let text = try? JSONEncoder().encode(message), let key = try? signingKey() else { return }
        await withTaskGroup(of: (Subscription, Outcome).self) { group in
            for one in wanting {
                guard let request = try? Self.request(text, to: one, signedBy: key, now: now()) else { continue }
                group.addTask { [post] in
                    for pause in [3.0, 15.0] {
                        let outcome = await post(request)
                        guard outcome == .unreachable else { return (one, outcome) }
                        try? await Task.sleep(nanoseconds: UInt64(pause * 1_000_000_000))
                    }
                    return (one, await post(request))
                }
            }
            for await (one, outcome) in group {
                switch outcome {
                case .delivered: break
                // Turned off in the phone's settings, or the icon deleted.
                case .gone:
                    try? ledger.change { $0.push?.subscriptions.removeAll { $0.endpoint == one.endpoint } }
                    note("A device no longer takes notifications.")
                case .refused: note("A notification was refused.")
                case .unreachable: note("A notification could not be sent.")
                }
            }
        }
    }

    /// By way of `curl`, and not Foundation's own: on Linux that wants a library
    /// which is not inside the binary, and `cadence` would then not start at all
    /// on a machine without it, over something most of them never do.
    nonisolated static let overTheNetwork: Post = { request in
        let body = FileManager.default.temporaryDirectory.appendingPathComponent("push-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: body) }
        guard (try? request.body.write(to: body)) != nil else { return .unreachable }
        func quoted(_ text: String) -> String {
            "\"" + text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
        }
        // Said to it privately: what a program is started with, anybody on the
        // machine can read. It goes nowhere it is sent on to.
        let orders = ["url = \(quoted(request.url.absoluteString))", "data-binary = \(quoted("@" + body.path))"]
            + request.headers.map { "header = \(quoted("\($0.key): \($0.value)"))" }
        let curl = Process(), input = Pipe(), output = Pipe()
        curl.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
        curl.arguments = ["-q", "--silent", "--max-time", "15", "--output", "/dev/null", "--write-out", "%{http_code}", "--config", "-"]
        curl.standardInput = input
        curl.standardOutput = output
        curl.standardError = FileHandle.nullDevice
        let ran = await withCheckedContinuation { (done: CheckedContinuation<Bool, Never>) in
            curl.terminationHandler = { _ in done.resume(returning: true) }
            do {
                try curl.run()
                try? input.fileHandleForWriting.write(contentsOf: Data((orders.joined(separator: "\n") + "\n").utf8))
                try? input.fileHandleForWriting.close()
            } catch {
                curl.terminationHandler = nil
                done.resume(returning: false)
            }
        }
        guard ran, let said = try? output.fileHandleForReading.readToEnd(),
              let status = Int(String(decoding: said, as: UTF8.self)), status > 0 else { return .unreachable }
        switch status {
        case 200..<300: return .delivered
        case 404, 410: return .gone
        case 429, 500...: return .unreachable
        default: return .refused
        }
    }

    static func request(
        _ text: Data, to one: Subscription, signedBy key: P256.Signing.PrivateKey, now: Date
    ) throws -> Request {
        guard let url = URL(string: one.endpoint), let point = decode(one.key), let secret = decode(one.secret) else {
            throw CocoaError(.coderInvalidValue)
        }
        return Request(url: url, headers: [
            "Content-Encoding": "aes128gcm",
            "Content-Type": "application/octet-stream",
            // A phone that was off for an hour does not want to hear it then.
            "TTL": "600",
            "Urgency": "high",
            "Authorization": try authorization(for: url, signedBy: key, now: now),
        ], body: try seal(text, for: point, secret: secret))
    }

    /// Who is sending (RFC 8292), which is only ever "whoever was given this
    /// address". Apple wants somebody to write to as well, and what it is told
    /// is nobody: whose server this is, is not its business.
    private static func authorization(for url: URL, signedBy key: P256.Signing.PrivateKey, now: Date) throws -> String {
        let origin = "\(url.scheme ?? "https")://\(url.host ?? "")" + (url.port.map { ":\($0)" } ?? "")
        let claims = "{\"aud\":\"\(origin)\",\"exp\":\(Int(now.timeIntervalSince1970) + 43_200),\"sub\":\"mailto:webpush@example.com\"}"
        let text = encode(Data(#"{"typ":"JWT","alg":"ES256"}"#.utf8)) + "." + encode(Data(claims.utf8))
        let signature = try key.signature(for: Data(text.utf8)).rawRepresentation
        return "vapid t=\(text).\(encode(signature)), k=\(encode(key.publicKey.x963Representation))"
    }

    /// RFC 8291, in one record. The two at the end are only given by a test.
    static func seal(
        _ text: Data, for point: Data, secret: Data,
        with own: P256.KeyAgreement.PrivateKey = .init(), salt: Data = Data((0..<16).map { _ in UInt8.random(in: .min ... .max) })
    ) throws -> Data {
        let theirs = try P256.KeyAgreement.PublicKey(x963Representation: point)
        let ours = own.publicKey.x963Representation
        let shared = try own.sharedSecretFromKeyAgreement(with: theirs).hkdfDerivedSymmetricKey(
            using: SHA256.self, salt: secret, sharedInfo: Data("WebPush: info\0".utf8) + point + ours, outputByteCount: 32
        )
        func derive(_ what: String, _ count: Int) -> SymmetricKey {
            HKDF<SHA256>.deriveKey(
                inputKeyMaterial: shared, salt: salt, info: Data("Content-Encoding: \(what)\0".utf8), outputByteCount: count
            )
        }
        let nonce = try AES.GCM.Nonce(data: derive("nonce", 12).withUnsafeBytes { Data($0) })
        // A 2 after the text says that this record is the last.
        let box = try AES.GCM.seal(text + Data([2]), using: derive("aes128gcm", 16), nonce: nonce)
        return salt + Data([0, 0, 16, 0, UInt8(ours.count)]) + ours + box.ciphertext + box.tag
    }

    // MARK: - As the web writes bytes

    nonisolated static func encode(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    nonisolated static func decode(_ text: String) -> Data? {
        let plain = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        return Data(base64Encoded: plain + String(repeating: "=", count: (4 - plain.count % 4) % 4))
    }
}
