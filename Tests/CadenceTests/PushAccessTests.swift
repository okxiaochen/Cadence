import XCTest
#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif
@testable import Cadence

/// What a device is told, when, and that nobody on the way can read it.
@MainActor
final class PushAccessTests: XCTestCase {
    private final class Posted: @unchecked Sendable {
        private let lock = NSLock()
        private var all: [PushAccess.Request] = []
        private var next = PushAccess.Outcome.delivered
        var requests: [PushAccess.Request] { lock.withLock { all } }
        var outcome: PushAccess.Outcome {
            get { lock.withLock { next } }
            set { lock.withLock { next = newValue } }
        }
        func take(_ request: PushAccess.Request) -> PushAccess.Outcome { lock.withLock { all.append(request); return next } }
    }

    private var folder: URL!
    private var ledger: DeviceLedger!
    private var database: AppDatabase!
    private var push: PushAccess!
    private var posted: Posted!
    private var now = Calendar.current.date(from: DateComponents(year: 2026, month: 8, day: 5, hour: 10))!
    private let phone = DeviceLedger.Device(id: "phone", name: "iPhone", hash: "x", added: Date(), lastSeen: Date())
    private let browser = P256.KeyAgreement.PrivateKey()
    private let secret = Data((0..<16).map { UInt8($0) })
    private let endpoint = "https://web.push.apple.com/abc"

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("push-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        ledger = DeviceLedger(besideDatabaseAt: folder.appendingPathComponent("cadence.sqlite").path)
        try ledger.write(.init(devices: [phone]))
        database = try AppDatabase.inMemory()
        posted = Posted()
        push = make()
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: folder) }

    private func make() -> PushAccess {
        PushAccess(ledger: ledger, database: database, now: { [unowned self] in self.now }, post: { [posted] in posted!.take($0) })
    }

    @discardableResult
    private func subscribe(_ endpoint: String? = nil, as device: DeviceLedger.Device? = nil) throws -> Bool {
        try push.subscribe(
            device ?? phone, endpoint: endpoint ?? self.endpoint,
            key: PushAccess.encode(browser.publicKey.x963Representation), secret: PushAccess.encode(secret)
        )
    }

    @discardableResult
    private func insert(_ title: String, in minutes: Double, allDay: Bool = false) throws -> (task: String, block: String) {
        try database.writer.write { db in
            let todo = try TodoRepository.insert(db, Todo(title: title))
            let start = now.addingTimeInterval(minutes * 60)
            let block = TimeBlock(taskID: todo.id, startAt: start, endAt: start.addingTimeInterval(1800), isAllDay: allDay)
            try TodoRepository.insertBlock(db, block)
            return (todo.id, block.id)
        }
    }

    /// Lets time pass the way it does, a few seconds at a go.
    private func pass(minutes: Double) async {
        for _ in 0..<Int(minutes * 12) {
            now.addTimeInterval(5)
            await push.look()?.value
        }
    }

    /// As the browser would read it.
    private func open(_ request: PushAccess.Request) throws -> PushAccess.Message {
        let body = request.body
        let salt = body.prefix(16), theirs = Data(body.dropFirst(21).prefix(65)), sealed = Data(body.dropFirst(86))
        let shared = try browser.sharedSecretFromKeyAgreement(with: .init(x963Representation: theirs)).hkdfDerivedSymmetricKey(
            using: SHA256.self, salt: secret,
            sharedInfo: Data("WebPush: info\0".utf8) + browser.publicKey.x963Representation + theirs, outputByteCount: 32
        )
        func derive(_ what: String, _ count: Int) -> SymmetricKey {
            HKDF<SHA256>.deriveKey(inputKeyMaterial: shared, salt: salt, info: Data("Content-Encoding: \(what)\0".utf8), outputByteCount: count)
        }
        let box = try AES.GCM.SealedBox(
            nonce: .init(data: derive("nonce", 12).withUnsafeBytes { Data($0) }), ciphertext: sealed.dropLast(16), tag: sealed.suffix(16)
        )
        let text = try AES.GCM.open(box, using: derive("aes128gcm", 16))
        XCTAssertEqual(text.last, 2)
        return try JSONDecoder().decode(PushAccess.Message.self, from: text.dropLast())
    }

    private func titles() throws -> [String] { try posted.requests.map { try open($0).title } }

    // MARK: - Sealing

    /// The worked example in RFC 8291, section 5.
    func testItSealsAsTheStandardDoes() async throws {
        func bytes(_ text: String) throws -> Data { try XCTUnwrap(PushAccess.decode(text)) }
        let sealed = try PushAccess.seal(
            Data("When I grow up, I want to be a watermelon".utf8),
            for: bytes("BCVxsr7N_eNgVRqvHtD0zTZsEc6-VV-JvLexhqUzORcxaOzi6-AYWXvTBHm4bjyPjs7Vd8pZGH6SRpkNtoIAiw4"),
            secret: bytes("BTBZMqHH6r4Tts7J_aSIgg"),
            with: .init(rawRepresentation: bytes("yfWPiYE-n46HLnH0KqZOF1fJJU3MYrct3AELtAQ-oRw")),
            salt: bytes("DGv6ra1nlYgDCS1FRnbzlw")
        )
        XCTAssertEqual(
            PushAccess.encode(sealed),
            "DGv6ra1nlYgDCS1FRnbzlwAAEABBBP4z9KsN6nGRTbVYI_c7VJSPQTBtkgcy27mlmlMoZIIgDll6e3vCYLocInmYWAmS6TlzAC8wEqKK6PBru3jl7A_yl95bQpu6cVPTpK4Mqgkf1CXztLVBSt2Ks3oZwbuwXPXLWyouBWLVWGNWQexSgSxsj_Qulcy4a-fN"
        )
    }

    func testItIsSignedAndSaysNothingInTheClear() async throws {
        try subscribe()
        try insert("Dentist", in: 1)
        await pass(minutes: 2)
        let request = try XCTUnwrap(posted.requests.first)
        XCTAssertFalse(String(decoding: request.body, as: UTF8.self).contains("Dentist"))
        XCTAssertEqual(request.headers["Content-Encoding"], "aes128gcm")

        let header = try XCTUnwrap(request.headers["Authorization"])
        let parts = header.dropFirst("vapid t=".count).components(separatedBy: ", k=")
        let token = parts[0].split(separator: ".").map(String.init)
        XCTAssertEqual(parts[1], try push.status(for: phone).key)
        let key = try P256.Signing.PublicKey(x963Representation: PushAccess.decode(parts[1])!)
        XCTAssertTrue(key.isValidSignature(
            try .init(rawRepresentation: PushAccess.decode(token[2])!), for: Data("\(token[0]).\(token[1])".utf8)
        ))
        XCTAssertTrue(String(decoding: PushAccess.decode(token[1])!, as: UTF8.self).contains(#""aud":"https://web.push.apple.com""#))
    }

    // MARK: - When

    func testOnceBeforeAndOnceWhenItStarts() async throws {
        try subscribe()
        let (task, _) = try insert("Dentist", in: 30)
        await pass(minutes: 24)
        XCTAssertEqual(try titles(), [])
        await pass(minutes: 2)
        XCTAssertEqual(try titles(), ["Up next: Dentist"])
        await pass(minutes: 30)
        XCTAssertEqual(try titles(), ["Up next: Dentist", "Dentist"])
        let last = try open(posted.requests[1])
        XCTAssertEqual(last.task, task)
        XCTAssertTrue(last.body.hasPrefix("Now until "), last.body)
    }

    func testOnlyWhatIsOpenAndHasAnHour() async throws {
        try subscribe()
        let done = try insert("Done", in: 10)
        let cancelled = try insert("Cancelled", in: 10)
        try insert("Some time today", in: 10, allDay: true)
        try await database.writer.write { db in
            try TodoRepository.complete(db, id: done.task, now: Date())
            try TodoRepository.setStatus(db, id: cancelled.task, status: .cancelled, now: Date())
        }
        await pass(minutes: 15)
        XCTAssertEqual(try titles(), [])
    }

    func testMovedItIsSaidAtItsNewTime() async throws {
        try subscribe()
        let (_, block) = try insert("Dentist", in: 7)
        await pass(minutes: 3)
        XCTAssertEqual(try titles(), ["Up next: Dentist"])
        try await database.writer.write { [now] db in
            try db.execute(
                sql: "UPDATE time_block SET startAt = ?, endAt = ? WHERE id = ?",
                arguments: [now.addingTimeInterval(3600), now.addingTimeInterval(5400), block]
            )
        }
        await pass(minutes: 50)
        XCTAssertEqual(try titles().count, 1, "not at the time it had")
        await pass(minutes: 12)
        XCTAssertEqual(try titles(), ["Up next: Dentist", "Up next: Dentist", "Dentist"])
    }

    /// Put on the calendar for a time that has gone by, or is under way.
    func testNothingIsSaidOfThePast() async throws {
        try subscribe()
        await pass(minutes: 4)
        try insert("Already going", in: -1)
        await pass(minutes: 4)
        XCTAssertEqual(try titles(), [])
    }

    func testStartingAgainRepeatsNothingAndMissesNothing() async throws {
        try subscribe()
        try insert("Dentist", in: 1)
        try insert("Call", in: 2)
        await pass(minutes: 1.5)
        XCTAssertEqual(try titles(), ["Dentist"])
        now.addTimeInterval(60)
        push = make()
        await pass(minutes: 1)
        XCTAssertEqual(try titles(), ["Dentist", "Call"])
        // Off for a day: that is not news.
        try insert("Yesterday's", in: 10)
        now.addTimeInterval(86_400)
        push = make()
        await pass(minutes: 1)
        XCTAssertEqual(try titles().count, 2)
    }

    // MARK: - Who

    func testItGoesWithTheDevice() async throws {
        try subscribe()
        XCTAssertEqual(try push.status(for: phone).endpoint, endpoint)
        try ledger.change { $0.devices = [] }
        XCTAssertEqual(push.subscriptions, [])
        XCTAssertFalse(try subscribe())
        try insert("Dentist", in: 1)
        await pass(minutes: 2)
        XCTAssertTrue(posted.requests.isEmpty)
    }

    func testADeviceHasOneAndCanStop() async throws {
        let key = try push.status(for: phone).key
        try subscribe()
        try subscribe("https://web.push.apple.com/another")
        XCTAssertEqual(push.subscriptions.map(\.endpoint), ["https://web.push.apple.com/another"])
        XCTAssertEqual(try make().status(for: phone).key, key, "a new key would put every device off")
        push.unsubscribe(phone.id)
        XCTAssertNil(try push.status(for: phone).endpoint)
    }

    func testOneThatIsGoneIsForgotten() async throws {
        try subscribe()
        posted.outcome = .refused
        await push.greet(phone).value
        XCTAssertEqual(push.subscriptions.count, 1)
        posted.outcome = .gone
        await push.greet(phone).value
        XCTAssertEqual(push.subscriptions, [])
    }

    func testItOnlyPostsToWhoeverMakesBrowsers() async throws {
        for wrong in [
            "", "http://web.push.apple.com/a", "https://localhost/a", "https://169.254.169.254/a", "https://evil.example/a",
            "https://web.push.apple.com.evil.example/a", "https://evilpush.apple.com/a", "https://web.push.apple.com:22/a",
            "https://x@web.push.apple.com/a", "file:///etc/passwd",
        ] { XCTAssertFalse(try subscribe(wrong), wrong) }
        for right in ["https://fcm.googleapis.com/fcm/send/a", "https://updates.push.services.mozilla.com/wpush/v2/a", "https://wns2-by3p.notify.windows.com/w/?token=a"] {
            XCTAssertTrue(try subscribe(right), right)
        }
        XCTAssertFalse(try push.subscribe(phone, endpoint: endpoint, key: "AAAA", secret: PushAccess.encode(secret)))
    }

    /// A list written before there were any must still let its devices in.
    func testAListFromBeforeReads() async throws {
        try Data(#"{"devices":[]}"#.utf8).write(to: ledger.file)
        XCTAssertNil(ledger.read().push)
    }
}
