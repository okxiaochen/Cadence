import Foundation
#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif

/// Letting an AI in, on a server that is on the internet.
///
/// Claude on a phone reaches Cadence from Anthropic's machines, so it cannot
/// be handed a cookie the way an iPad is. The Model Context Protocol says how
/// it is done instead, and it is OAuth: the AI sends its user to a page here,
/// the page asks, and the AI is given a token. What the user does is press
/// Allow — on a device that has been added already, which is what says it is
/// them. No password, for the reason `WebSharing` gives.
///
/// An AI is **not a device**. Its token opens `/mcp` and nothing else: it
/// cannot open the page, sync, read the calendar's titles or let anybody else
/// in; and a device's cookie is no use at `/mcp`. The two are kept in two
/// lists so that neither can be taken for the other by forgetting to ask.
@MainActor
final class AgentAccess {
    typealias Agent = DeviceLedger.Agent

    /// What somebody did wrong, as OAuth names it and in words.
    struct Refusal: LocalizedError {
        var code: String
        var why: String
        var errorDescription: String? { why }
    }

    private let ledger: DeviceLedger
    /// `https://…`, with nothing after the name.
    let address: String
    private let now: () -> Date
    var note: (String) -> Void = { _ in }

    /// Allowed, and not yet collected. Not written down: they last a minute or
    /// two, and a server that starts again in the middle is asked again.
    private var grants: [String: Grant] = [:]
    private var saveSeenAfter: [String: Date] = [:]

    private struct Grant {
        var request: Request
        var name: String
        var expires: Date
    }

    static let scope = "tasks"
    private static let accessLasts: TimeInterval = 86_400
    /// How long a refresh token goes on working after it has been exchanged.
    /// The answer may have been lost, or two copies of one AI may have asked
    /// at once; cutting either off means its user connecting it all over again.
    private static let refreshLingers: TimeInterval = 86_400

    init(ledger: DeviceLedger, address: String, now: @escaping () -> Date = Date.init) {
        self.ledger = ledger
        self.address = address
        self.now = now
    }

    var resource: String { address + "/mcp" }

    // MARK: - What it says about itself

    /// Where a client that knows only the address of `/mcp` finds the rest.
    func description(at path: String) -> [String: Any]? {
        switch path {
        case "/.well-known/oauth-protected-resource", "/.well-known/oauth-protected-resource/mcp":
            [
                "resource": resource, "resource_name": "Cadence",
                "authorization_servers": [address],
                "scopes_supported": [Self.scope], "bearer_methods_supported": ["header"],
            ]
        case "/.well-known/oauth-authorization-server":
            [
                "issuer": address,
                "authorization_endpoint": address + "/oauth/authorize",
                "token_endpoint": address + "/oauth/token",
                "registration_endpoint": address + "/oauth/register",
                "scopes_supported": [Self.scope],
                "response_types_supported": ["code"],
                "grant_types_supported": ["authorization_code", "refresh_token"],
                "token_endpoint_auth_methods_supported": ["none"],
                "code_challenge_methods_supported": ["S256"],
                "authorization_response_iss_parameter_supported": true,
            ]
        default: nil
        }
    }

    /// Sent with every 401, and how a client learns that there is a way in.
    var challenge: String {
        "WWW-Authenticate: Bearer resource_metadata=\"\(address)/.well-known/oauth-protected-resource/mcp\", "
            + "scope=\"\(Self.scope)\""
    }

    // MARK: - Registering

    /// Who a client says it is. Anybody may say anything, so it is worth
    /// nothing until somebody has read it on the page and pressed Allow —
    /// and there is nothing to remember either: the id a client is given *is*
    /// what it said. Kept in a list instead, that list would be the one thing
    /// here a stranger could make grow.
    private struct Client: Codable {
        var name: String
        var redirects: [String]
    }

    func register(_ body: Data) throws -> [String: Any] {
        struct Asked: Decodable {
            var client_name: String?
            var redirect_uris: [String]
        }
        guard let asked = try? JSONDecoder().decode(Asked.self, from: body), !asked.redirect_uris.isEmpty,
              asked.redirect_uris.count <= 10, asked.redirect_uris.allSatisfy({ Self.destination($0) != nil })
        else { throw Refusal(code: "invalid_redirect_uri", why: "It has to say where to return to, over HTTPS.") }

        let client = Client(name: Self.presentable(asked.client_name), redirects: asked.redirect_uris)
        let id = Self.base64URL(try JSONEncoder().encode(client))
        // It comes back in an address, where there is only so much room.
        guard id.utf8.count <= 4096 else { throw Refusal(code: "invalid_client_metadata", why: "That is too long.") }
        return [
            "client_id": id, "client_id_issued_at": Int(now().timeIntervalSince1970),
            "client_name": client.name, "redirect_uris": client.redirects,
            "grant_types": ["authorization_code", "refresh_token"], "response_types": ["code"],
            "token_endpoint_auth_method": "none", "scope": Self.scope,
        ]
    }

    private static func client(_ id: String) -> Client? {
        decodeBase64URL(id).flatMap { try? JSONDecoder().decode(Client.self, from: $0) }
    }

    /// One line, short, and nothing in it that would rearrange the line.
    private static func presentable(_ name: String?) -> String {
        let plain = (name ?? "").unicodeScalars.filter {
            ![.control, .format, .lineSeparator, .paragraphSeparator, .surrogate, .privateUse, .unassigned]
                .contains($0.properties.generalCategory)
        }
        let text = String(String.UnicodeScalarView(plain)).trimmingCharacters(in: .whitespaces)
        return text.isEmpty ? "An AI" : String(text.prefix(40))
    }

    // MARK: - Where an answer may be sent

    struct Destination: Equatable {
        /// What to call it on the page.
        var place: String
        /// Somewhere Cadence has heard of. Anywhere else gets a warning: the
        /// name an AI gives itself is its own claim, and this is not.
        var isKnown: Bool
        /// This computer, on whatever port was free.
        var isLoopback: Bool
    }

    private static let known = ["claude.ai", "claude.com", "chatgpt.com"]
    /// Programs that are opened by an address of their own.
    private static let programs = ["cursor": "Cursor", "vscode": "Visual Studio Code", "claude": "the Claude app"]

    static func destination(_ text: String) -> Destination? {
        // A browser and `URLComponents` do not agree about every address.
        // These are the characters neither has two opinions on.
        let plain = Set("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~:/?[]=&%+,")
        guard text.utf8.count <= 1024, text.allSatisfy(plain.contains),
              let parts = URLComponents(string: text), let scheme = parts.scheme?.lowercased(),
              parts.user == nil, parts.password == nil, parts.fragment == nil else { return nil }
        if let program = programs[scheme] { return Destination(place: program, isKnown: true, isLoopback: false) }
        guard let host = parts.host?.lowercased(), !host.isEmpty else { return nil }
        let isLoopback = ["localhost", "127.0.0.1", "[::1]", "::1"].contains(host)
        if isLoopback, scheme == "http" { return Destination(place: "this computer", isKnown: true, isLoopback: true) }
        guard scheme == "https" else { return nil }
        return Destination(place: host, isKnown: known.contains(host), isLoopback: false)
    }

    /// Letter for letter, except that a program on this computer listens on
    /// whichever port it was given.
    private static func matches(_ asked: String, _ registered: String) -> Bool {
        if asked == registered { return true }
        guard destination(asked)?.isLoopback == true, destination(registered)?.isLoopback == true,
              var one = URLComponents(string: asked), var other = URLComponents(string: registered) else { return false }
        one.port = nil
        other.port = nil
        return one.string == other.string
    }

    // MARK: - Asking

    /// What the AI's user arrives at the page with.
    struct Request: Codable, Equatable {
        var client_id: String
        var redirect_uri: String
        var response_type: String
        var code_challenge: String?
        var code_challenge_method: String?
        var state: String?
        var resource: String?
    }

    struct Question: Encodable, Equatable {
        var name: String
        var place: String
        var isKnown: Bool
    }

    /// Anything wrong is said on the page, and never sent back to where the
    /// request says: until these have passed, that is only what it says.
    func question(_ request: Request) throws -> Question {
        guard let client = Self.client(request.client_id) else {
            throw Refusal(code: "invalid_client", why: "This AI has not introduced itself. Remove it where you added it, and add it again.")
        }
        guard client.redirects.contains(where: { Self.matches(request.redirect_uri, $0) }),
              let destination = Self.destination(request.redirect_uri) else {
            throw Refusal(code: "invalid_request", why: "It asks to be answered somewhere it did not say it would be.")
        }
        guard request.response_type == "code", request.code_challenge_method == "S256",
              let challenge = request.code_challenge, challenge.count == 43 else {
            throw Refusal(code: "invalid_request", why: "It is asking in a way that is no longer safe.")
        }
        guard isHere(request.resource) else {
            throw Refusal(code: "invalid_target", why: "It is asking for something other than this Cadence.")
        }
        return Question(name: client.name, place: destination.place, isKnown: destination.isKnown)
    }

    private func isHere(_ wanted: String?) -> Bool {
        guard let wanted, !wanted.isEmpty else { return true }
        return [resource, resource + "/", address, address + "/"].contains(wanted)
    }

    /// The address to send the browser on to, with the answer in it.
    func answer(_ request: Request, allowed: Bool) throws -> String {
        let question = try question(request)
        var items = [("iss", address)]
        if let state = request.state { items.append(("state", state)) }
        if allowed {
            let code = DeviceLedger.randomToken(bytes: 32)
            grants = grants.filter { $0.value.expires > now() }
            grants[DeviceLedger.hash(code)] = Grant(
                request: request, name: question.name, expires: now().addingTimeInterval(120)
            )
            items.append(("code", code))
        } else {
            items.append(("error", "access_denied"))
        }
        let query = items.map { "\($0)=\(Self.escaped($1))" }.joined(separator: "&")
        return request.redirect_uri + (request.redirect_uri.contains("?") ? "&" : "?") + query
    }

    // MARK: - Tokens

    func token(_ form: [String: String]) throws -> [String: Any] {
        guard isHere(form["resource"]) else {
            throw Refusal(code: "invalid_target", why: "These tokens are for \(resource).")
        }
        switch form["grant_type"] {
        case "authorization_code": return try exchange(form)
        case "refresh_token": return try refresh(form)
        default: throw Refusal(code: "unsupported_grant_type", why: "Only a code or a refresh token.")
        }
    }

    private func exchange(_ form: [String: String]) throws -> [String: Any] {
        // Gone whether or not the rest is right: a code is tried once.
        guard let grant = grants.removeValue(forKey: DeviceLedger.hash(form["code"] ?? "")), grant.expires > now(),
              grant.request.client_id == form["client_id"], grant.request.redirect_uri == form["redirect_uri"],
              let verifier = form["code_verifier"], (43...128).contains(verifier.utf8.count),
              Self.base64URL(Data(SHA256.hash(data: Data(verifier.utf8)))) == grant.request.code_challenge
        else { throw Refusal(code: "invalid_grant", why: "That code does not work, or no longer does.") }

        let (reply, access, refresh) = issue()
        try ledger.change { contents in
            contents.agents = (contents.agents ?? []) + [Agent(
                id: UUID().uuidString, name: grant.name, client: DeviceLedger.hash(grant.request.client_id),
                added: now(), lastSeen: now(), access: [access], refresh: [refresh]
            )]
        }
        note("Connected \(grant.name).")
        return reply
    }

    private func refresh(_ form: [String: String]) throws -> [String: Any] {
        let hash = DeviceLedger.hash(form["refresh_token"] ?? "")
        let client = DeviceLedger.hash(form["client_id"] ?? "")
        let now = now()
        let (reply, access, refresh) = issue()
        let found = try ledger.change { contents -> Bool in
            guard let index = contents.agents?.firstIndex(where: { agent in
                agent.client == client && agent.refresh.contains { $0.hash == hash && ($0.expires ?? .distantFuture) > now }
            }), var agent = contents.agents?[index] else { return false }
            agent.refresh = agent.refresh.map { token in
                var token = token
                if token.hash == hash, token.expires == nil { token.expires = now.addingTimeInterval(Self.refreshLingers) }
                return token
            }
            agent.refresh = agent.refresh.filter { ($0.expires ?? .distantFuture) > now }.suffix(7) + [refresh]
            agent.access = agent.access.filter { ($0.expires ?? .distantFuture) > now }.suffix(7) + [access]
            contents.agents?[index] = agent
            return true
        }
        guard found else { throw Refusal(code: "invalid_grant", why: "Cadence no longer knows this one. Connect it again.") }
        return reply
    }

    private func issue() -> (reply: [String: Any], access: DeviceLedger.Token, refresh: DeviceLedger.Token) {
        let access = DeviceLedger.randomToken(bytes: 32), refresh = DeviceLedger.randomToken(bytes: 32)
        return (
            [
                "access_token": access, "token_type": "Bearer", "expires_in": Int(Self.accessLasts),
                "refresh_token": refresh, "scope": Self.scope,
            ],
            .init(hash: DeviceLedger.hash(access), expires: now().addingTimeInterval(Self.accessLasts)),
            .init(hash: DeviceLedger.hash(refresh), expires: nil)
        )
    }

    // MARK: - Who is asking

    var agents: [Agent] { ledger.read().agents ?? [] }

    /// Read from the list each time, so that one removed is out on its next
    /// request, whatever it was told about how long its token would last.
    func agent(authorization header: String?) -> Agent? {
        guard let header, header.lowercased().hasPrefix("bearer ") else { return nil }
        let hash = DeviceLedger.hash(header.dropFirst(7).trimmingCharacters(in: .whitespaces))
        let now = now()
        return agents.first { $0.access.contains { $0.hash == hash && ($0.expires ?? .distantPast) > now } }
    }

    func saw(_ agent: Agent) {
        let now = now()
        guard now >= saveSeenAfter[agent.id, default: .distantPast] else { return }
        saveSeenAfter[agent.id] = now.addingTimeInterval(600)
        try? ledger.change { contents in
            guard let index = contents.agents?.firstIndex(where: { $0.id == agent.id }) else { return }
            contents.agents?[index].lastSeen = now
        }
    }

    func remove(_ id: String) {
        try? ledger.change { $0.agents?.removeAll { $0.id == id } }
    }

    // MARK: - Spelling

    /// `application/x-www-form-urlencoded`, which is what `/oauth/token` is
    /// asked in. A name said twice is not one to choose between.
    static func form(_ data: Data) -> [String: String]? {
        var out: [String: String] = [:]
        for pair in String(decoding: data, as: UTF8.self).split(separator: "&") {
            let sides = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false).map {
                $0.replacingOccurrences(of: "+", with: " ").removingPercentEncoding
            }
            guard let name = sides[0], let value = sides.count == 2 ? sides[1] : "", out[name] == nil else { return nil }
            out[name] = value
        }
        return out
    }

    private static func escaped(_ text: String) -> String {
        let plain = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
        return text.addingPercentEncoding(withAllowedCharacters: plain) ?? ""
    }

    static func base64URL(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    private static func decodeBase64URL(_ text: String) -> Data? {
        guard text.utf8.count <= 4096 else { return nil }
        let plain = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        return Data(base64Encoded: plain + String(repeating: "=", count: (4 - plain.count % 4) % 4))
    }
}
