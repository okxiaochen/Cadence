import XCTest
#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif
@testable import Cadence

/// How an AI is let in, and every way of getting in without being.
@MainActor
final class AgentAccessTests: XCTestCase {
    private var folder: URL!
    private var ledger: DeviceLedger!
    private var access: AgentAccess!
    private var now = Date(timeIntervalSince1970: 1_800_000_000)

    private let claude = "https://claude.ai/api/mcp/auth_callback"
    private let verifier = String(repeating: "v", count: 50)

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("agents-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        ledger = DeviceLedger(besideDatabaseAt: folder.appendingPathComponent("cadence.sqlite").path)
        access = AgentAccess(ledger: ledger, address: "https://tasks.example.com") { [unowned self] in self.now }
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: folder) }

    private func register(_ redirects: [String], name: String = "Claude") throws -> String {
        let body = try JSONSerialization.data(withJSONObject: ["client_name": name, "redirect_uris": redirects])
        return try XCTUnwrap(access.register(body)["client_id"] as? String)
    }

    private func request(_ client: String, to redirect: String? = nil) -> AgentAccess.Request {
        .init(
            client_id: client, redirect_uri: redirect ?? claude, response_type: "code",
            code_challenge: AgentAccess.base64URL(Data(SHA256.hash(data: Data(verifier.utf8)))),
            code_challenge_method: "S256", state: "a b&c", resource: "https://tasks.example.com/mcp"
        )
    }

    private func query(_ address: String) -> [String: String] {
        Dictionary(uniqueKeysWithValues: (URLComponents(string: address)?.queryItems ?? []).map { ($0.name, $0.value ?? "") })
    }

    private func exchange(_ code: String, _ client: String, _ changes: [String: String] = [:]) throws -> [String: Any] {
        try access.token([
            "grant_type": "authorization_code", "code": code, "client_id": client,
            "redirect_uri": claude, "code_verifier": verifier,
        ].merging(changes) { $1 })
    }

    private func connected() throws -> (client: String, access: String, refresh: String) {
        let client = try register([claude])
        let reply = try exchange(try XCTUnwrap(query(try access.answer(request(client), allowed: true))["code"]), client)
        return (client, try XCTUnwrap(reply["access_token"] as? String), try XCTUnwrap(reply["refresh_token"] as? String))
    }

    private func refresh(_ token: String, _ client: String) throws -> (access: String, refresh: String) {
        let reply = try access.token(["grant_type": "refresh_token", "refresh_token": token, "client_id": client])
        return (try XCTUnwrap(reply["access_token"] as? String), try XCTUnwrap(reply["refresh_token"] as? String))
    }

    private func code(of work: () throws -> Any) -> String? {
        do { _ = try work(); return nil } catch { return (error as? AgentAccess.Refusal)?.code ?? "\(error)" }
    }

    func testAllowingItLetsItIn() async throws {
        let client = try register([claude])
        XCTAssertEqual(try access.question(request(client)), .init(name: "Claude", place: "claude.ai", isKnown: true))
        XCTAssertTrue(access.agents.isEmpty, "asking is not being allowed")

        let back = query(try access.answer(request(client), allowed: true))
        XCTAssertEqual(back["state"], "a b&c")
        XCTAssertEqual(back["iss"], "https://tasks.example.com")
        let reply = try exchange(try XCTUnwrap(back["code"]), client)
        let token = try XCTUnwrap(reply["access_token"] as? String)
        XCTAssertEqual(access.agent(authorization: "Bearer \(token)")?.name, "Claude")

        let written = String(decoding: try Data(contentsOf: ledger.file), as: UTF8.self)
        XCTAssertFalse(written.contains(token), "the token itself was written down")
        XCTAssertFalse(written.contains(try XCTUnwrap(reply["refresh_token"] as? String)))
    }

    func testSayingNoSendsBackNoCode() async throws {
        let back = query(try access.answer(request(try register([claude])), allowed: false))
        XCTAssertEqual(back["error"], "access_denied")
        XCTAssertNil(back["code"])
        XCTAssertEqual(back["state"], "a b&c")
    }

    func testACodeWorksOnceAndOnlyForWhoeverAsked() async throws {
        let client = try register([claude]), other = try register([claude], name: "Other")
        func fresh() throws -> String { try XCTUnwrap(query(try access.answer(request(client), allowed: true))["code"]) }

        for change in [
            ["code_verifier": String(repeating: "w", count: 50)], ["code_verifier": ""], ["client_id": other],
            ["redirect_uri": "https://claude.ai/elsewhere"],
        ] {
            let code = try fresh()
            XCTAssertEqual(self.code { try exchange(code, client, change) }, "invalid_grant", "\(change)")
            XCTAssertEqual(self.code { try exchange(code, client) }, "invalid_grant", "it was tried once already")
        }
        let used = try fresh()
        _ = try exchange(used, client)
        XCTAssertEqual(code { try exchange(used, client) }, "invalid_grant")

        let late = try fresh()
        now += 121
        XCTAssertEqual(code { try exchange(late, client) }, "invalid_grant")
        XCTAssertEqual(code { try exchange(try fresh(), client, ["resource": "https://elsewhere.example/mcp"]) }, "invalid_target")
    }

    func testAnAnswerOnlyGoesWhereItWasRegisteredToGo() async throws {
        let client = try register([claude])
        for elsewhere in ["https://evil.example/", claude + "/", claude + "?x", "https://claude.ai.evil.example/api/mcp/auth_callback"] {
            XCTAssertEqual(code { try access.answer(request(client, to: elsewhere), allowed: true) }, "invalid_request", elsewhere)
        }
        XCTAssertEqual(code { try access.answer(request("made-up"), allowed: true) }, "invalid_client")

        // A program on this computer has whatever port was free.
        let local = try register(["http://localhost/callback"])
        XCTAssertNoThrow(try access.question(request(local, to: "http://localhost:3118/callback")))
        XCTAssertNotNil(code { try access.question(request(local, to: "http://localhost:3118/other")) })
        XCTAssertNotNil(code { try access.question(request(local, to: "http://127.0.0.1:3118/callback")) })
        XCTAssertNotNil(code { try access.question(request(client, to: "https://claude.ai:444/api/mcp/auth_callback")) })
    }

    func testPlacesAnAnswerMayNeverGo() async throws {
        for bad in [
            "javascript:alert(1)", "data:text/html,x", "http://evil.example/", "https://claude.ai@evil.example/",
            "https://evil.example\\@claude.ai/", "https://claude.ai/#x", "https://", "file:///etc/passwd", "",
            "https://claude.ai/\r\nX: y", "https://clаude.ai/",
        ] { XCTAssertNil(AgentAccess.destination(bad), bad) }
        XCTAssertEqual(AgentAccess.destination("https://evil.example/")?.isKnown, false)
        XCTAssertEqual(AgentAccess.destination("https://claude.ai.evil.example/")?.isKnown, false)
        XCTAssertEqual(code { try access.register(Data("{\"redirect_uris\":[]}".utf8)) }, "invalid_redirect_uri")
        XCTAssertEqual(code { try access.register(Data("no".utf8)) }, "invalid_redirect_uri")
    }

    func testANameCannotRearrangeThePage() async throws {
        let client = try register([claude], name: "  Cla\u{202E}ude\n" + String(repeating: "x", count: 200))
        let name = try access.question(request(client)).name
        XCTAssertTrue(name.hasPrefix("Claude"))
        XCTAssertEqual(name.count, 40)
        XCTAssertEqual(try access.question(request(try register([claude], name: ""))).name, "An AI")
    }

    func testAskingWithoutAChallengeIsRefused() async throws {
        let client = try register([claude])
        var plain = request(client)
        plain.code_challenge_method = "plain"
        XCTAssertNotNil(code { try access.answer(plain, allowed: true) })
        plain = request(client)
        plain.code_challenge = nil
        XCTAssertNotNil(code { try access.answer(plain, allowed: true) })
        plain = request(client)
        plain.resource = "https://elsewhere.example/mcp"
        XCTAssertEqual(code { try access.answer(plain, allowed: true) }, "invalid_target")
    }

    func testItStaysInByRefreshing() async throws {
        let first = try connected()
        now += 86_401
        XCTAssertNil(access.agent(authorization: "Bearer \(first.access)"), "a day is a day")
        let second = try refresh(first.refresh, first.client)
        XCTAssertNotNil(access.agent(authorization: "Bearer \(second.access)"))
        XCTAssertEqual(access.agents.count, 1)

        // Two of one AI at once, or an answer that was lost: both go on.
        let also = try refresh(first.refresh, first.client)
        XCTAssertNoThrow(try refresh(second.refresh, first.client))
        XCTAssertNoThrow(try refresh(also.refresh, first.client))

        now += 86_401
        XCTAssertEqual(code { try refresh(first.refresh, first.client) }, "invalid_grant", "an old one ends")
        XCTAssertEqual(code { try refresh("made-up", first.client) }, "invalid_grant")
        let other = try register([claude], name: "Other")
        let third = try connected()
        XCTAssertEqual(code { try refresh(third.refresh, other) }, "invalid_grant", "somebody else's")
    }

    func testALongLifeDoesNotFillTheList() async throws {
        var token = try connected()
        for _ in 0..<60 {
            now += 3600
            let next = try refresh(token.refresh, token.client)
            token = (token.client, next.access, next.refresh)
        }
        XCTAssertLessThanOrEqual(access.agents[0].refresh.count, 8)
        XCTAssertLessThanOrEqual(access.agents[0].access.count, 8)
        XCTAssertNotNil(access.agent(authorization: "bearer \(token.access)"))
    }

    func testRemovingItPutsItOutAtOnceAndForGood() async throws {
        let mine = try connected()
        let agent = try XCTUnwrap(access.agent(authorization: "Bearer \(mine.access)"))
        access.remove(agent.id)
        access.saw(agent)
        XCTAssertNil(access.agent(authorization: "Bearer \(mine.access)"))
        XCTAssertEqual(code { try refresh(mine.refresh, mine.client) }, "invalid_grant")
        XCTAssertTrue(access.agents.isEmpty)
    }

    /// An AI is not a device and a device is not an AI, in either direction.
    func testNeitherCanBeTakenForTheOther() async throws {
        let sharing = WebSharing(
            model: AppModel(database: try .inMemory()), preferences: .shared, ledger: ledger,
            port: 0, listensBeyondLoopback: false, address: "https://tasks.example.com"
        )
        let pairing = sharing.beginPairing()
        guard case .paired(let cookie) = sharing.redeem(code: pairing.secret, deviceName: "iPad") else { return XCTFail() }
        let mine = try connected()
        XCTAssertNil(sharing.device(holding: mine.access))
        XCTAssertNil(sharing.device(holding: mine.refresh))
        XCTAssertNil(access.agent(authorization: "Bearer \(cookie)"))
        XCTAssertNil(access.agent(authorization: "Bearer \(mine.refresh)"), "a refresh token is not a way in")

        // And writing one list leaves the other alone.
        let device = try XCTUnwrap(sharing.device(holding: cookie))
        XCTAssertEqual(sharing.listing(for: device)?.agents?.map(\.name), ["Claude"])
        XCTAssertEqual(sharing.listing(for: device)?.mcp, "https://tasks.example.com/mcp")
        sharing.remove(device)
        XCTAssertEqual(access.agents.map(\.name), ["Claude"])
    }

    /// The list a server has when it is updated to this was written without
    /// any AIs in it. Read as nothing at all, it would put every device out.
    func testAListFromBeforeThereWereAnyIsStillRead() async throws {
        let before = #"{"devices":[{"id":"A","name":"iPad","hash":"h","added":0,"lastSeen":0}],"address":"https://tasks.example.com"}"#
        try Data(before.utf8).write(to: ledger.file)
        XCTAssertEqual(ledger.read().devices.map(\.name), ["iPad"])
        _ = try connected()
        XCTAssertEqual(ledger.read().devices.map(\.name), ["iPad"])
    }

    func testReadingAForm() async throws {
        XCTAssertEqual(AgentAccess.form(Data("a=1+2&b=%26%3D&c=".utf8)), ["a": "1 2", "b": "&=", "c": ""])
        XCTAssertNil(AgentAccess.form(Data("a=1&a=2".utf8)))
    }
}
