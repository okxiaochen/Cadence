import Foundation
#if canImport(AppKit)
import AppKit
#endif

/// The page over HTTP: in a browser on this Mac, and — when asked — on the
/// other devices its owner has added.
///
/// It began as a Debug-only server for driving the page from a script, and
/// that is still what `/debug/…` is. What changed is who else may ask.
///
/// **Two kinds of caller, told apart by where the connection came from.** One
/// that arrived over loopback *and* addressed this machine by a loopback name
/// is the person at the keyboard, and is let in as before: anything able to
/// open that socket can already run `cadence` against the same database. Both
/// halves matter — a page in a browser here can be made to resolve its own
/// name to 127.0.0.1, and the `Host` it then sends is the only thing that
/// gives it away.
///
/// Everybody else needs a device cookie (`WebSharing`), whatever name they
/// used. There is no list of names this Mac answers to, because it cannot be
/// known: a Tailscale name, a `.local` name, an address the router chose this
/// morning. The cookie is what is checked, and a cookie belongs to one host
/// name, so a page elsewhere that points its own name at this Mac arrives
/// without one.
@MainActor
final class WebServer {
    /// Who can get as far as asking, and who is let in without a cookie.
    struct Reach {
        /// Listening on every address, or on this machine's own alone.
        var beyondLoopback: Bool
        /// Whether being on this machine is enough. True of somebody's Mac;
        /// not of a server, which other people may have accounts on.
        var trustsLoopback: Bool
        /// Whether a device that has been added is let in at all.
        var admitsDevices: Bool
        /// `https://…` when this is on the internet, with something in front
        /// that does the encrypting. A page made anywhere else is then not
        /// ours, and a browser is told never to come any other way.
        var address: String?

        static let thisMac = Reach(beyondLoopback: false, trustsLoopback: true, admitsDevices: false)
        static let network = Reach(beyondLoopback: true, trustsLoopback: true, admitsDevices: true)
        /// Behind an SSH tunnel everything arrives over loopback, so that is
        /// the one address it needs — and the one it must not wave through.
        static func server(beyondLoopback: Bool, address: String? = nil) -> Reach {
            Reach(beyondLoopback: beyondLoopback, trustsLoopback: false, admitsDevices: true, address: address)
        }
    }

    #if DEBUG
    typealias Evaluate = (_ source: String, _ reply: @escaping (String) -> Void) -> Void
    /// Answers a question about the window itself: `window` for where its
    /// parts are, `snapshot` for a picture of what the web view has drawn.
    typealias Inspect = (_ what: String, _ reply: @escaping (_ type: String, _ body: Data) -> Void) -> Void
    var evaluate: Evaluate?
    var inspect: Inspect?
    #endif

    let port: UInt16
    let reach: Reach
    private let source: any DispatchSourceRead
    private unowned let sharing: WebSharing

    /// Requests waiting to hear that the state has moved on.
    private var waiting: [Waiter] = []
    private var waitSerial = 0

    /// Callers who have not finished asking, oldest first.
    private var arriving: [Link] = []

    /// What a stranger may make this keep in memory. The limits are for
    /// somebody nobody has added; a Mac handing over all its tasks is known
    /// by its cookie before the first of them is read.
    private enum Limit {
        static let head = 16 << 10
        static let strangersBody = 8 << 10
        static let body = 32 << 20
        static let arriving = 128
    }

    struct Failure: LocalizedError {
        var errorDescription: String?
    }

    /// A plain socket, and not `NWListener`, which this was first written on.
    /// That listener answered on Wi-Fi and never on the Tailscale interface —
    /// not bound to every address, not bound to that address alone — while a
    /// socket bound the ordinary way answered on both. Measured, on the one
    /// address that was the reason for opening the port at all.
    init(port: UInt16, reach: Reach, sharing: WebSharing) throws {
        self.port = port
        self.reach = reach
        self.sharing = sharing

        // This Mac only is not "unanswered from outside": it is not listening
        // there. Otherwise both families at once, because a `.local` name is
        // as likely to be looked up as IPv6 as not.
        #if canImport(Glibc)
        let stream = Int32(SOCK_STREAM.rawValue)
        #else
        let stream = SOCK_STREAM
        #endif
        var family = reach.beyondLoopback ? AF_INET6 : AF_INET
        var descriptor = socket(family, stream, 0)
        if descriptor < 0, family == AF_INET6 {
            // A container with IPv6 switched off has no such family at all.
            family = AF_INET
            descriptor = socket(family, stream, 0)
        }
        guard descriptor >= 0 else { throw Failure(errorDescription: String(cString: strerror(errno))) }

        var yes: Int32 = 1
        var no: Int32 = 0
        setsockopt(descriptor, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        let bound: Int32
        if family == AF_INET {
            var address = sockaddr_in()
            #if canImport(Darwin)
            address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            #endif
            address.sin_family = sa_family_t(AF_INET)
            address.sin_port = port.bigEndian
            address.sin_addr.s_addr = inet_addr(reach.beyondLoopback ? "0.0.0.0" : "127.0.0.1")
            bound = withUnsafePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
        } else {
            setsockopt(descriptor, Int32(IPPROTO_IPV6), IPV6_V6ONLY, &no, socklen_t(MemoryLayout<Int32>.size))
            var address = sockaddr_in6()
            #if canImport(Darwin)
            address.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
            #endif
            address.sin6_family = sa_family_t(AF_INET6)
            address.sin6_port = port.bigEndian
            address.sin6_addr = in6addr_any
            bound = withUnsafePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in6>.size))
                }
            }
        }
        guard bound == 0, listen(descriptor, 64) == 0 else {
            let why = String(cString: strerror(errno))
            close(descriptor)
            throw Failure(errorDescription: why)
        }
        _ = fcntl(descriptor, F_SETFL, fcntl(descriptor, F_GETFL) | O_NONBLOCK)

        let listener = descriptor
        source = DispatchSource.makeReadSource(fileDescriptor: listener, queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.acceptAll(from: listener) }
        }
        source.setCancelHandler { close(listener) }
        source.resume()
        // Not handed to anything this process starts, nor to itself when it
        // starts again: the port would still be taken.
        _ = fcntl(listener, F_SETFD, FD_CLOEXEC)
    }

    func stop() {
        // Left in place, the monitor of a listener that has been replaced
        // goes on taking the events its successor is waiting for — and every
        // action after the setting was changed was never answered.
        #if canImport(AppKit)
        if let eventMonitor { NSEvent.removeMonitor(eventMonitor) }
        eventMonitor = nil
        #endif
        source.cancel()
        waiting.forEach { $0.link.close() }
        waiting = []
        arriving.forEach { $0.close() }
        arriving = []
    }

    /// The state has been rebuilt: everybody waiting on it hears now.
    func stateChanged(_ bridge: WebBridge) {
        guard !waiting.isEmpty else { return }
        let version = bridge.version
        let ready = waiting.filter { $0.bridge === bridge && version > $0.after }
        waiting.removeAll { $0.bridge === bridge && version > $0.after }
        ready.forEach { Self.send(on: $0.link, "200 OK", "application/json", Data("{\"version\":\(version)}".utf8)) }
    }

    /// The tasks have changed: every Mac that keeps a copy hears now.
    func syncChanged() {
        guard let seq = sharing.sync?.seq else { return }
        let ready = waiting.filter { $0.bridge == nil && seq > Int64($0.after) }
        waiting.removeAll { $0.bridge == nil && seq > Int64($0.after) }
        ready.forEach { Self.send(on: $0.link, "200 OK", "application/json", Data("{\"seq\":\(seq)}".utf8)) }
    }

    // MARK: - Connections

    /// One caller, for the length of one request.
    private final class Link {
        let io: DispatchIO
        let cameOverLoopback: Bool
        var buffer = Data()
        /// The request without its body, once that much has arrived.
        var head: Request?
        /// How much of a body to keep, decided once the head is here.
        var limit = 0
        /// How much has been read and thrown away.
        var skipped = 0
        var asked = false
        var isOpen = true

        init(descriptor: Int32, cameOverLoopback: Bool) {
            self.cameOverLoopback = cameOverLoopback
            io = DispatchIO(type: .stream, fileDescriptor: descriptor, queue: .main) { _ in closeSocket(descriptor) }
            io.setLimit(lowWater: 1)
        }

        func close() {
            guard isOpen else { return }
            isOpen = false
            io.close(flags: .stop)
        }
    }

    private func acceptAll(from listener: Int32) {
        while true {
            var storage = sockaddr_storage()
            var length = socklen_t(MemoryLayout<sockaddr_storage>.size)
            let descriptor = withUnsafeMutablePointer(to: &storage) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { accept(listener, $0, &length) }
            }
            guard descriptor >= 0 else { return }

            // Without this, a caller that hangs up before its answer is
            // written ends the whole app: writing to a closed socket is a
            // signal, and the default thing to do with that signal is die.
            // Linux has no such option on a socket; `cadence serve` ignores
            // the signal for the whole process instead.
            #if canImport(Darwin)
            var yes: Int32 = 1
            setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout<Int32>.size))
            #endif
            _ = fcntl(descriptor, F_SETFL, fcntl(descriptor, F_GETFL) | O_NONBLOCK)

            _ = fcntl(descriptor, F_SETFD, FD_CLOEXEC)

            let link = Link(descriptor: descriptor, cameOverLoopback: Self.isLoopback(storage))
            // A request that never finishes arriving is not kept company.
            DispatchQueue.main.asyncAfter(deadline: .now() + 20) { [weak self] in
                if !link.asked { link.close() }
                self?.arriving.removeAll { !$0.isOpen || $0.asked }
            }
            // Nor are very many of them at once. The oldest goes, because it
            // is the one that has had longest to say something.
            arriving.removeAll { !$0.isOpen || $0.asked }
            arriving.append(link)
            if arriving.count > Limit.arriving { arriving.removeFirst().close() }
            read(link)
        }
    }

    /// A piece at a time, and the next one asked for when this one has been
    /// dealt with. Asked for everything at once, `DispatchIO` reads as fast as
    /// it is sent to and leaves it in a queue: twenty callers with 20 MB each
    /// had 200 MB in there, on a machine with 256, all of it to be refused.
    private func read(_ link: Link) {
        let piece = 64 << 10
        var got = 0
        link.io.read(offset: 0, length: piece, queue: .main) { [weak self] done, data, error in
            MainActor.assumeIsolated {
                guard let self, link.isOpen else { return }
                got += data?.count ?? 0
                if !link.asked {
                    if let data, !data.isEmpty { link.buffer.append(contentsOf: data) }
                    guard self.take(link) else { return link.close() }
                }
                guard done else { return }
                if error == 0, got == piece { return self.read(link) }
                // Hung up — before asking, or while waiting to be told of a
                // change.
                let wasWaiting = self.waiting.contains { $0.link === link }
                self.waiting.removeAll { $0.link === link }
                if wasWaiting || !link.asked || error != 0 { link.close() }
            }
        }
    }

    /// Reads as much of a request as has arrived, and answers it once it is
    /// all there. False if it is not going to be.
    private func take(_ link: Link) -> Bool {
        if link.head == nil {
            guard let end = link.buffer.range(of: Data("\r\n\r\n".utf8)) else { return link.buffer.count <= Limit.head }
            guard end.lowerBound <= Limit.head, let head = Request(head: link.buffer[..<end.lowerBound]) else { return false }
            guard head.length <= Limit.body else { return false }
            link.head = head
            link.buffer = Data(link.buffer[end.upperBound...])
            let isMore = head.length > Limit.strangersBody
            link.limit = isMore && isKnown(head, on: link) ? Limit.body : Limit.strangersBody
        }
        guard var request = link.head else { return false }
        // More than a stranger may say. Heard out, so that a Mac that has been
        // taken off the list reads why and not a connection cut short — but
        // none of it is kept.
        if request.length > link.limit {
            link.skipped += link.buffer.count
            link.buffer = Data()
            guard link.skipped >= request.length else { return true }
            link.asked = true
            Self.send(
                on: link, "401 Unauthorized", "application/json", Data(Self.notAdded.utf8),
                headers: request.path == "/mcp" ? [sharing.agents?.challenge].compactMap { $0 } : []
            )
            return true
        }
        guard link.buffer.count >= request.length else { return true }
        request.body = Data(link.buffer.prefix(request.length))
        link.asked = true
        link.buffer = Data()
        respond(to: request, on: link)
        return true
    }

    private static let notAdded = "{\"ok\":false,\"error\":\"This device has not been added.\"}"

    private func isLocal(_ request: Request, on link: Link) -> Bool {
        let host = request.headers["host"] ?? ""
        return reach.trustsLoopback && link.cameOverLoopback
            && (host == "127.0.0.1:\(port)" || host == "localhost:\(port)")
    }

    private func isKnown(_ request: Request, on link: Link) -> Bool {
        isLocal(request, on: link)
            || (request.path == "/mcp" && sharing.agents?.agent(authorization: request.headers["authorization"]) != nil)
            || request.cookie(WebSharing.cookieName).flatMap { sharing.device(holding: $0) } != nil
    }

    private static func isLoopback(_ storage: sockaddr_storage) -> Bool {
        var storage = storage
        if storage.ss_family == sa_family_t(AF_INET) {
            return withUnsafePointer(to: &storage) {
                $0.withMemoryRebound(to: sockaddr_in.self, capacity: 1) {
                    UInt32(bigEndian: $0.pointee.sin_addr.s_addr) >> 24 == 127
                }
            }
        }
        guard storage.ss_family == sa_family_t(AF_INET6) else { return false }
        return withUnsafePointer(to: &storage) {
            $0.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) {
                let bytes = withUnsafeBytes(of: $0.pointee.sin6_addr) { Array($0) }
                // ::1, or an IPv4 caller as a listener for both families
                // hears it: ::ffff:127.x.x.x.
                if bytes.dropLast().allSatisfy({ $0 == 0 }), bytes[15] == 1 { return true }
                return bytes[..<10].allSatisfy { $0 == 0 } && bytes[10] == 0xff && bytes[11] == 0xff && bytes[12] == 127
            }
        }
    }

    private static func send(
        on link: Link,
        _ status: String, _ type: String, _ body: Data, headers: [String] = [], allowsInlineScript: Bool = false
    ) {
        guard link.isOpen else { return }
        // Somebody who asks and then does not listen is not waited for either.
        DispatchQueue.main.asyncAfter(deadline: .now() + 60) { link.close() }
        var head = "HTTP/1.1 \(status)\r\n"
        head += "Content-Type: \(type)\r\n"
        head += "Content-Length: \(body.count)\r\n"
        head += "Cache-Control: no-store\r\n"
        head += "X-Content-Type-Options: nosniff\r\n"
        head += "X-Frame-Options: DENY\r\n"
        head += "Referrer-Policy: no-referrer\r\n"
        head += "X-Robots-Tag: noindex\r\n"
        // What a task says is escaped before it is drawn. This is for the day
        // some of it is not: nothing but the page's own files runs or is sent
        // anywhere. The pairing page has its script inside it, being the one
        // file a stranger is given, and shows nothing anybody wrote.
        head += "Content-Security-Policy: default-src 'self'; img-src 'self' data:; style-src 'self' 'unsafe-inline'; "
            + "\(allowsInlineScript ? "script-src 'unsafe-inline'; " : "")"
            + "object-src 'none'; base-uri 'none'; form-action 'self'; frame-ancestors 'none'\r\n"
        for header in headers { head += header + "\r\n" }
        head += "Connection: close\r\n\r\n"
        let bytes = Data(head.utf8) + body
        let data = bytes.withUnsafeBytes { DispatchData(bytes: $0) }
        link.io.write(offset: 0, data: data, queue: .main) { done, _, _ in
            if done { link.close() }
        }
    }

    // MARK: - Requests

    private func respond(to request: Request, on link: Link) {
        func send(
            _ status: String, _ type: String, _ body: Data, headers: [String] = [], allowsInlineScript: Bool = false
        ) {
            let always = reach.address == nil ? [] : ["Strict-Transport-Security: max-age=31536000"]
            Self.send(on: link, status, type, body, headers: headers + always, allowsInlineScript: allowsInlineScript)
        }
        func json(_ text: String, status: String = "200 OK", headers: [String] = []) {
            send(status, "application/json", Data(text.utf8), headers: headers)
        }
        func redirect(_ path: String) {
            send("303 See Other", "text/plain", Data(), headers: ["Location: \(path)"])
        }

        let host = request.headers["host"] ?? ""
        let isLocal = isLocal(request, on: link)

        // A browser says where a request was made from. One made from some
        // other page — a form on a site that guessed this address — is not
        // ours, cookie or no cookie.
        if request.method != "GET", let origin = request.headers["origin"],
           origin != "https://\(host)", origin != "http://\(host)" || reach.address != nil {
            return json("{\"ok\":false,\"error\":\"Wrong origin.\"}", status: "403 Forbidden")
        }

        // What "Add to Home Screen" reads. Given to anybody, because it says
        // nothing: the one thing of value in it is a handoff code, and that
        // is only put in for a caller who already has it.
        if request.method == "GET", request.path == "/manifest.webmanifest" {
            let code = request.query["h"] ?? ""
            let start = sharing.isHandoff(code) ? "/pair#\(code)" : "/"
            let manifest: [String: Any] = [
                "name": "Cadence", "short_name": "Cadence",
                "display": "standalone", "scope": "/", "start_url": start,
                "icons": [["src": "/icon.png", "sizes": "180x180", "type": "image/png"]],
            ]
            let data = (try? JSONSerialization.data(withJSONObject: manifest)) ?? Data("{}".utf8)
            return send("200 OK", "application/manifest+json", data)
        }

        if let agents = sharing.agents, answer(request, about: agents, send: { send($0, $1, $2, headers: $3, allowsInlineScript: $4) }) {
            return
        }

        if let widgets = sharing.widgets,
           answer(request, about: widgets, send: { send($0, $1, $2, headers: $3, allowsInlineScript: $4) }) {
            return
        }

        var cookie: [String] = []
        var device: WebSharing.Device?
        if !isLocal {
            guard reach.admitsDevices else {
                return json("{\"ok\":false,\"error\":\"Wrong host.\"}", status: "403 Forbidden")
            }
            sharing.heardFromAnotherDevice()
            let token = request.cookie(WebSharing.cookieName)
            let known = token.flatMap { sharing.device(holding: $0) }

            switch (request.method, request.path) {
            case ("GET", "/pair"):
                if known != nil { return redirect("/") }
                guard let page = WebAssets.file(at: "pair.html") else {
                    return send("404 Not Found", "text/plain", Data("Not found".utf8))
                }
                // The page says where to ask for a code, and that is not the
                // same place for both.
                let html = String(decoding: page.data, as: UTF8.self)
                    .replacingOccurrences(of: "<html ", with: reach.trustsLoopback ? "<html " : "<html data-home=\"server\" ")
                return send("200 OK", page.type, Data(html.utf8), allowsInlineScript: true)

            case ("POST", "/pair"):
                let body = (try? JSONSerialization.jsonObject(with: request.body)) as? [String: Any] ?? [:]
                let code = body["code"] as? String ?? ""
                switch sharing.redeem(code: code, deviceName: body["name"] as? String ?? "") {
                case .paired(let token):
                    return json("{\"ok\":true}", headers: [WebSharing.cookieHeader(token, secure: reach.address != nil)])
                case .refused(let why):
                    return json(WebReply.make(error: why), status: "403 Forbidden")
                }

            default:
                break
            }

            guard let known, let token else {
                // Somebody typing the address gets the page that explains;
                // a script asking for data gets told no.
                if request.method == "GET", request.path == "/" || request.path == "/index.html" {
                    return redirect("/pair")
                }
                return json(Self.notAdded, status: "401 Unauthorized")
            }
            sharing.sawDevice(known)
            device = known
            if request.method == "POST", request.path == "/api/handoff" {
                return json("{\"code\":\"\(sharing.handoff(for: known) ?? "")\"}")
            }
            if request.path == "/api/push" || request.path == "/api/push/off", let push = sharing.push {
                return answer(request, about: push, from: known, json: { json($0, status: $1) })
            }
            if request.path == "/api/devices" || request.path.hasPrefix("/api/devices/"), let listing = sharing.listing(for: known) {
                func answer(_ value: some Encodable) {
                    send("200 OK", "application/json", (try? JSONEncoder().encode(value)) ?? Data("{}".utf8))
                }
                switch (request.method, request.path) {
                case ("GET", "/api/devices"):
                    return answer(listing)
                case ("POST", "/api/devices/add"):
                    return answer(sharing.beginPairing())
                case ("POST", "/api/devices/cancel"):
                    sharing.cancelPairing()
                    return json("{\"ok\":true}")
                case ("POST", "/api/devices/remove"):
                    let body = (try? JSONSerialization.jsonObject(with: request.body)) as? [String: Any]
                    let id = body?["id"] as? String ?? ""
                    if let gone = sharing.devices.first(where: { $0.id == id }) { sharing.remove(gone) }
                    sharing.agents?.remove(id)
                    sharing.widgets?.remove(id)
                    return json("{\"ok\":true}")
                default:
                    break
                }
            }
            // Opening the page pushes the cookie's end date out again, so a
            // device in use is never asked twice and one put in a drawer for
            // a year is.
            if request.path == "/" { cookie = [WebSharing.cookieHeader(token, secure: reach.address != nil)] }
        } else if request.path == "/pair" {
            return redirect("/")
        }

        // Only where one is wanted: a Mac that syncs has no view, and making
        // it one would put somebody else's out.
        lazy var bridge = sharing.bridge(for: device)

        switch (request.method, request.path) {
        case ("GET", "/api/version"):
            // `?after=12` is a question that waits for its answer: nothing
            // comes back until there is a version past 12, or 25 seconds have
            // gone by. A page across a network is then told the moment
            // something changes, without asking four times a second.
            guard let after = request.query["after"].flatMap(Int.init), bridge.version <= after else {
                return json("{\"version\":\(bridge.version)}")
            }
            let view = bridge
            hold(link, after: after, bridge: view) { "{\"version\":\(view.version)}" }

        // The same question about the tasks themselves, from a Mac that keeps
        // a copy of them. The page's count also moves for what is merely on
        // show, and does not for a change to something that is not.
        case ("GET", "/api/sync"):
            guard let sync = sharing.sync else {
                return json(WebReply.make(error: "This Cadence is not a server."), status: "404 Not Found")
            }
            guard let after = request.query["after"].flatMap(Int.init), sync.seq <= Int64(after) else {
                return json("{\"seq\":\(sync.seq)}")
            }
            hold(link, after: after, bridge: nil) { "{\"seq\":\(sync.seq)}" }

        case ("POST", "/api/sync"):
            guard let sync = sharing.sync else {
                return json(WebReply.make(error: "This Cadence is not a server."), status: "404 Not Found")
            }
            do {
                send("200 OK", "application/json", try sync.answer(request.body))
            } catch {
                json(WebReply.make(error: error.localizedDescription), status: "409 Conflict")
            }

        case ("POST", "/api/calendar"):
            guard sharing.sync != nil, let device else {
                return json(WebReply.make(error: "This Cadence is not a server."), status: "404 Not Found")
            }
            guard let events = try? JSONDecoder().decode([SharedEvent].self, from: request.body), events.count <= 20_000 else {
                return json(WebReply.make(error: "Not a calendar."), status: "400 Bad Request")
            }
            SharedCalendar.shared.take(events, from: device.id)
            json("{\"ok\":true}")

        // Asked by every page, and there are none to be had here.
        case ("GET", "/api/push"):
            json("{}")

        case ("GET", "/api/state"):
            json(bridge.stateJSON)

        case ("POST", "/api/call"):
            guard let body = try? JSONSerialization.jsonObject(with: request.body) as? [String: Any],
                  let action = body["action"] as? String else {
                return json(WebReply.make(error: "Not an action."), status: "400 Bad Request")
            }
            let reply: String
            do {
                reply = WebReply.make(result: try bridge.perform(action, body["args"] as? [String: Any] ?? [:]))
            } catch {
                reply = WebReply.make(error: error.localizedDescription)
            }
            endEvent { json(reply) }

        case ("GET", let path) where !path.hasPrefix("/debug/"):
            guard let file = WebAssets.file(at: path) else {
                return send("404 Not Found", "text/plain", Data("Not found".utf8))
            }
            send("200 OK", file.type, file.data, headers: cookie)

        default:
            #if DEBUG
            if isLocal, debug(request, send: { send($0, $1, $2) }) { return }
            #endif
            send("404 Not Found", "text/plain", Data("Not found".utf8))
        }
    }

    // MARK: - An AI

    /// The way in for an AI, and what is there when it is in. False if the
    /// request is about something else.
    private func answer(
        _ request: Request, about agents: AgentAccess,
        send: (_ status: String, _ type: String, _ body: Data, _ headers: [String], _ allowsInlineScript: Bool) -> Void
    ) -> Bool {
        func json(_ object: [String: Any], status: String = "200 OK", headers: [String] = []) {
            let data = try? JSONSerialization.data(withJSONObject: object, options: [.withoutEscapingSlashes])
            send(status, "application/json", data ?? Data("{}".utf8), headers, false)
        }
        /// As a program expects to be told, which is what these are asked by.
        func oauth(_ work: () throws -> [String: Any], status: String = "200 OK") {
            do {
                json(try work(), status: status)
            } catch let refusal as AgentAccess.Refusal {
                json(["error": refusal.code, "error_description": refusal.why], status: "400 Bad Request")
            } catch {
                json(["error": "server_error", "error_description": error.localizedDescription], status: "500 Internal Server Error")
            }
        }
        /// As a page does.
        func page(_ work: () throws -> Any) {
            // The person has to be at a device that is in. That is the whole
            // of what makes pressing Allow mean something.
            guard request.cookie(WebSharing.cookieName).flatMap({ sharing.device(holding: $0) }) != nil else {
                return json(["ok": false, "error": "This device has not been added."], status: "401 Unauthorized")
            }
            do {
                json(["ok": true, "result": try work()])
            } catch {
                json(["ok": false, "error": error.localizedDescription])
            }
        }
        func asked(_ data: Data) throws -> AgentAccess.Request {
            do { return try JSONDecoder().decode(AgentAccess.Request.self, from: data) } catch {
                throw AgentAccess.Refusal(code: "invalid_request", why: "There is something missing from what it asked.")
            }
        }

        switch (request.method, request.path) {
        case ("GET", let path) where path.hasPrefix("/.well-known/"):
            guard let description = agents.description(at: path) else {
                send("404 Not Found", "text/plain", Data("Not found".utf8), [], false)
                break
            }
            json(description)

        case ("POST", "/oauth/register"):
            oauth({ try agents.register(request.body) }, status: "201 Created")

        case ("GET", "/oauth/authorize"):
            guard let file = WebAssets.file(at: "authorize.html") else {
                send("404 Not Found", "text/plain", Data("Not found".utf8), [], false)
                break
            }
            send("200 OK", file.type, file.data, [], true)

        case ("POST", "/oauth/question"):
            page {
                let question = try agents.question(try asked(request.body))
                return ["name": question.name, "place": question.place, "isKnown": question.isKnown] as [String: Any]
            }

        case ("POST", "/oauth/answer"):
            page {
                let body = (try? JSONSerialization.jsonObject(with: request.body)) as? [String: Any]
                let inner = try JSONSerialization.data(withJSONObject: body?["request"] as? [String: Any] ?? [:])
                return ["to": try agents.answer(try asked(inner), allowed: body?["allowed"] as? Bool ?? false)]
            }

        case ("POST", "/oauth/token"):
            oauth {
                guard let form = AgentAccess.form(request.body) else {
                    throw AgentAccess.Refusal(code: "invalid_request", why: "That was not a form.")
                }
                return try agents.token(form)
            }

        case (_, "/mcp"):
            guard let agent = agents.agent(authorization: request.headers["authorization"]) else {
                json(["error": "invalid_token"], status: "401 Unauthorized", headers: [agents.challenge])
                break
            }
            guard request.method == "POST" else {
                send("405 Method Not Allowed", "text/plain", Data(), ["Allow: POST"], false)
                break
            }
            agents.saw(agent)
            #if canImport(AppKit)
            send("404 Not Found", "text/plain", Data(), [], false)
            #else
            let answer = MCP.answer(request.body, header: { request.headers[$0] }) {
                let context = CLIContext(now: Date(), databasePath: nil, database: sharing.database)
                context.meetings = SharedCalendar.shared.asMeetings
                return context
            }
            let status = [200: "200 OK", 202: "202 Accepted", 400: "400 Bad Request", 404: "404 Not Found"][answer.status]
            send(status ?? "200 OK", "application/json", Data((answer.body?.compact() ?? "").utf8), [], false)
            #endif

        default:
            return false
        }
        return true
    }

    /// Whatever has to do with a phone's widget. False for the rest.
    private func answer(
        _ request: Request, about widgets: WidgetAccess, send: (String, String, Data, [String], Bool) -> Void
    ) -> Bool {
        func json(_ value: some Encodable, status: String = "200 OK") {
            send(status, "application/json", (try? JSONEncoder().encode(value)) ?? Data("{}".utf8), [], false)
        }
        func refuse(_ why: String, status: String = "401 Unauthorized") { json(["error": why], status: status) }
        /// The phone the page is open on, which has to be one that is in.
        var device: WebSharing.Device? {
            request.cookie(WebSharing.cookieName).flatMap { sharing.device(holding: $0) }
        }
        var body: [String: Any] {
            (try? JSONSerialization.jsonObject(with: request.body)) as? [String: Any] ?? [:]
        }

        switch (request.method, request.path) {
        case ("GET", "/widget"):
            guard device != nil else {
                send("303 See Other", "text/plain", Data(), ["Location: /pair?next=/widget"], false)
                break
            }
            guard let file = WebAssets.file(at: "widget.html") else {
                send("404 Not Found", "text/plain", Data("Not found".utf8), [], false)
                break
            }
            send("200 OK", file.type, file.data, [], true)

        // Given to anybody: Scripting fetches it, with no cookie, and all that
        // is in it is in the repository.
        case ("GET", "/widget/Cadence.scripting"):
            guard let script = WidgetAccess.script() else {
                send("404 Not Found", "text/plain", Data("Not found".utf8), [], false)
                break
            }
            send("200 OK", "application/zip", script, [], false)

        case ("POST", "/api/widget/code"):
            guard let device else { refuse("This device has not been added."); break }
            json(["code": widgets.offer(for: device)])

        case ("POST", "/api/widget/key"):
            guard let key = try? widgets.redeem(body["code"] as? String ?? "") else {
                refuse("That code does not work, or no longer does.", status: "403 Forbidden")
                break
            }
            json(["key": key])

        case ("GET", "/api/widget"), ("POST", "/api/widget/done"):
            guard let widget = widgets.widget(authorization: request.headers["authorization"]) else {
                refuse("This widget is not connected.")
                break
            }
            widgets.saw(widget)
            do {
                if request.method == "GET" {
                    let list = WidgetAccess.List(rawValue: request.query["list"] ?? "") ?? .today
                    json(try widgets.tasks(list, showsOverdue: sharing.showsOverdue, for: widget))
                } else if try widgets.setDone(body["id"] as? String ?? "", body["done"] as? Bool ?? true, for: widget) {
                    json(["ok": true])
                } else {
                    refuse("That is not on the list any more.", status: "404 Not Found")
                }
            } catch {
                refuse("Cadence could not do that.", status: "500 Internal Server Error")
            }

        default:
            return false
        }
        return true
    }

    /// Whether the device that is asking gets notifications.
    private func answer(
        _ request: Request, about push: PushAccess, from device: WebSharing.Device, json: (String, String) -> Void
    ) {
        do {
            switch (request.method, request.path) {
            case ("GET", "/api/push"):
                json(String(decoding: try JSONEncoder().encode(push.status(for: device)), as: UTF8.self), "200 OK")
            case ("POST", "/api/push"):
                let body = (try? JSONSerialization.jsonObject(with: request.body)) as? [String: Any] ?? [:]
                guard try push.subscribe(
                    device, endpoint: body["endpoint"] as? String ?? "",
                    key: body["key"] as? String ?? "", secret: body["secret"] as? String ?? ""
                ) else {
                    return json(WebReply.make(error: "Cadence does not know how to reach this browser."), "400 Bad Request")
                }
                if body["hello"] as? Bool == true { _ = push.greet(device) }
                json("{\"ok\":true}", "200 OK")
            case ("POST", "/api/push/off"):
                push.unsubscribe(device.id)
                json("{\"ok\":true}", "200 OK")
            default:
                json(WebReply.make(error: "Not found."), "404 Not Found")
            }
        } catch {
            json(WebReply.make(error: "Cadence could not do that."), "500 Internal Server Error")
        }
    }

    /// Keeps a caller until there is something to say, or 25 seconds.
    private func hold(_ link: Link, after: Int, bridge: WebBridge?, otherwise: @escaping () -> String) {
        waitSerial += 1
        let serial = waitSerial
        waiting.append(Waiter(serial: serial, after: after, link: link, bridge: bridge))
        if waiting.count > 64 { waiting.removeFirst().link.close() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 25) { [weak self] in
            guard let self, let index = self.waiting.firstIndex(where: { $0.serial == serial }) else { return }
            self.waiting.remove(at: index)
            Self.send(on: link, "200 OK", "application/json", Data(otherwise().utf8))
        }
    }

    #if DEBUG
    /// What a script working on the page may ask of the app. Debug builds
    /// only, and only from this Mac: none of it is offered to a device.
    private func debug(_ request: Request, send: @escaping (String, String, Data) -> Void) -> Bool {
        func json(_ text: String) { send("200 OK", "application/json", Data(text.utf8)) }

        switch (request.method, request.path) {
        // Runs a script in the window's own web view and returns what it
        // evaluated to. The browser shows how the page behaves in a browser;
        // this is how to ask the same question of WebKit inside the app.
        case ("POST", "/debug/eval"):
            guard let evaluate else { json("{\"error\":\"There is no window.\"}"); return true }
            evaluate(String(decoding: request.body, as: UTF8.self)) { [weak self] text in
                MainActor.assumeIsolated { self?.endEvent { json(text) } ?? json(text) }
            }

        // The window as AppKit has it: frames, insets, where the buttons are.
        // The browser cannot be asked any of this, and reading the code is
        // not the same as asking.
        case ("GET", "/debug/window"), ("GET", "/debug/snapshot"),
             // Closing or minimising the window is otherwise a press on a
             // button, which a script can only make by bringing the app forward.
             ("POST", "/debug/close"), ("POST", "/debug/minimise"):
            guard let inspect else { json("{\"window\":false}"); return true }
            inspect(String(request.path.dropFirst("/debug/".count))) { send("200 OK", $0, $1) }

        // Which view a press at "x,y" (from the window's top-left) would go
        // to, and whether it would move the window. Asked rather than
        // pressed: a real press would bring the window forward.
        case ("POST", "/debug/hit"):
            guard let inspect else { json("{}"); return true }
            inspect("hit:" + String(decoding: request.body, as: UTF8.self)) { send("200 OK", $0, $1) }

        // What the "Add a Device" button in Settings does, for a script that
        // cannot press it. The body is how many minutes the link is good for.
        case ("POST", "/debug/pair"):
            let minutes = Double(String(decoding: request.body, as: UTF8.self)) ?? 10
            let pairing = sharing.beginPairing(lasting: minutes * 60)
            let links = sharing.addresses.map { sharing.pairingLink(host: $0.host, pairing: pairing) }
            let data = try? JSONSerialization.data(withJSONObject: [
                "secret": pairing.secret, "digits": pairing.digits ?? "", "links": links,
            ])
            send("200 OK", "application/json", data ?? Data("{}".utf8))

        // What Settings › Devices is showing, and its Remove button.
        case ("GET", "/debug/sharing"):
            let data = try? JSONSerialization.data(withJSONObject: [
                "access": sharing.access.rawValue,
                "devices": sharing.devices.map { ["id": $0.id, "name": $0.name] },
                "offering": sharing.pairing != nil,
                "addresses": sharing.addresses.map(\.host),
                "problem": sharing.problem ?? "",
            ] as [String: Any])
            send("200 OK", "application/json", data ?? Data("{}".utf8))

        case ("POST", "/debug/forget"):
            let id = String(decoding: request.body, as: UTF8.self)
            sharing.devices.filter { $0.id == id }.forEach(sharing.remove)
            json("{\"ok\":true}")

        #if os(macOS)
        // Settings › Storage: what it says, and its three buttons.
        case ("GET", "/debug/sync"):
            json(Self.describe(sharing.debugSync))
        case ("POST", "/debug/sync"):
            guard let sync = sharing.debugSync else { json("{}"); return true }
            let asked = String(decoding: request.body, as: UTF8.self)
            switch asked {
            case "leave": sync.leave(); json(Self.describe(sync))
            case "now": sync.syncNow(); json(Self.describe(sync))
            // Settings › Devices, when the devices are a server's.
            case "devices", "offer":
                Task {
                    do {
                        if asked == "offer" {
                            let offer = try await sync.offerDevice()
                            json(WebReply.make(result: ["link": offer.link, "digits": offer.pairing.digits ?? ""]))
                        } else {
                            json(WebReply.make(result: try await sync.devices().devices.map(\.name)))
                        }
                    } catch {
                        json(WebReply.make(error: error.localizedDescription))
                    }
                }
            default:
                Task {
                    do {
                        try await sync.join(address: asked, digits: "")
                        json(Self.describe(sync))
                    } catch {
                        json(WebReply.make(error: error.localizedDescription))
                    }
                }
            }
        #endif

        // The picker in Settings › Devices, for the same reason. Answered
        // before it is done: changing it replaces this listener.
        case ("POST", "/debug/access"):
            let asked = WebSharing.Access(rawValue: String(decoding: request.body, as: UTF8.self))
            json(asked == nil ? "{\"ok\":false}" : "{\"ok\":true}")
            if let asked {
                DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(150)) { [sharing] in
                    sharing.access = asked
                }
            }

        default:
            return false
        }
        return true
    }
    #endif

    #if DEBUG && os(macOS)
    private static func describe(_ sync: SyncEngine?) -> String {
        let data = try? JSONSerialization.data(withJSONObject: [
            "status": sync.map { "\($0.status)" } ?? "none", "waiting": sync?.waiting ?? 0, "server": sync?.server ?? "",
        ] as [String: Any])
        return String(decoding: data ?? Data("{}".utf8), as: UTF8.self)
    }
    #endif

    /// Puts an event through the application, and answers once it has been.
    ///
    /// The undo manager closes its group "at the end of the event", and that
    /// means AppKit's event loop coming round, not the run loop turning. In
    /// the window every action follows the click or key press that caused it,
    /// so each is its own undo step. Over HTTP nothing is an event: a group
    /// was measured still open half a second after the request that opened
    /// it, and three block moves a script made came back as a single undo —
    /// a failure the window does not have, reported by the only thing able to
    /// test it. Closing the group by hand from `perform` was tried and is
    /// wrong: the manager still believes its group is open, begins no new
    /// one, and the next registration throws.
    ///
    /// None of which there is on a server: its undo (`UndoManager` in
    /// `LinuxPlatform.swift`) takes each registration as a step.
    #if !canImport(AppKit)
    private func endEvent(then work: @escaping () -> Void) { work() }
    #else
    private var eventWaiters: [Int: () -> Void] = [:]
    private var eventMonitor: Any?
    /// Shared, so no two listeners ever wait on the same number.
    private static var eventSerial = 0

    private func endEvent(then work: @escaping () -> Void) {
        if eventMonitor == nil {
            eventMonitor = NSEvent.addLocalMonitorForEvents(matching: .applicationDefined) { [weak self] event in
                guard event.subtype.rawValue == Self.eventSubtype else { return event }
                return MainActor.assumeIsolated {
                    // Not one of ours: somebody else's to answer.
                    guard let self, let waiting = self.eventWaiters.removeValue(forKey: event.data1) else { return event }
                    // After the event, not during it.
                    DispatchQueue.main.async(execute: waiting)
                    return nil
                }
            }
        }
        Self.eventSerial += 1
        let eventSerial = Self.eventSerial
        guard let event = NSEvent.otherEvent(
            with: .applicationDefined, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: 0, context: nil, subtype: Self.eventSubtype, data1: eventSerial, data2: 0
        ) else { return work() }
        eventWaiters[eventSerial] = work
        NSApp.postEvent(event, atStart: false)
    }

    private static let eventSubtype: Int16 = 0x4344
    #endif

    private struct Waiter {
        var serial: Int
        var after: Int
        var link: Link
        /// Whose view is being waited on. Nil is the tasks themselves.
        var bridge: WebBridge?
    }

    /// As much of HTTP as a page and a test script speak.
    private struct Request {
        var method: String
        var path: String
        var query: [String: String] = [:]
        var headers: [String: String] = [:]
        /// How much body is to come, and then the body.
        var length = 0
        var body = Data()

        /// From everything above the blank line. Nil if it is not a request.
        init?(head data: Data) {
            let lines = String(decoding: data, as: UTF8.self)
                .components(separatedBy: "\r\n")
            let parts = (lines.first ?? "").split(separator: " ")
            guard parts.count >= 2 else { return nil }

            method = String(parts[0])
            let target = parts[1].split(separator: "?", maxSplits: 1)
            path = String(target.first ?? "/")
            if target.count == 2 {
                for pair in target[1].split(separator: "&") {
                    let sides = pair.split(separator: "=", maxSplits: 1)
                    query[String(sides[0])] = sides.count == 2 ? String(sides[1]) : ""
                }
            }
            for line in lines.dropFirst() {
                guard let colon = line.firstIndex(of: ":") else { continue }
                headers[line[..<colon].lowercased()] =
                    line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            }

            // Said in the ordinary way or not at all: a body in chunks would be
            // taken for no body.
            length = Int(headers["content-length"] ?? "0") ?? -1
            guard length >= 0, headers["transfer-encoding"] == nil else { return nil }
        }

        func cookie(_ name: String) -> String? {
            for part in (headers["cookie"] ?? "").split(separator: ";") {
                let sides = part.trimmingCharacters(in: .whitespaces).split(separator: "=", maxSplits: 1)
                if sides.count == 2, sides[0] == name { return String(sides[1]) }
            }
            return nil
        }
    }
}

/// `close`, where a method of the same name is nearer.
private func closeSocket(_ descriptor: Int32) { _ = close(descriptor) }
