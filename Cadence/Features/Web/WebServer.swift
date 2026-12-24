import AppKit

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
    enum Reach { case thisMac, network }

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
        let family = reach == .thisMac ? AF_INET : AF_INET6
        let descriptor = socket(family, SOCK_STREAM, 0)
        guard descriptor >= 0 else { throw Failure(errorDescription: String(cString: strerror(errno))) }

        var yes: Int32 = 1
        var no: Int32 = 0
        setsockopt(descriptor, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        let bound: Int32
        if reach == .thisMac {
            var address = sockaddr_in()
            address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            address.sin_family = sa_family_t(AF_INET)
            address.sin_port = port.bigEndian
            address.sin_addr.s_addr = inet_addr("127.0.0.1")
            bound = withUnsafePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
        } else {
            setsockopt(descriptor, IPPROTO_IPV6, IPV6_V6ONLY, &no, socklen_t(MemoryLayout<Int32>.size))
            var address = sockaddr_in6()
            address.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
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

        source = DispatchSource.makeReadSource(fileDescriptor: descriptor, queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.acceptAll(from: descriptor) }
        }
        source.setCancelHandler { close(descriptor) }
        source.resume()
    }

    func stop() {
        // Left in place, the monitor of a listener that has been replaced
        // goes on taking the events its successor is waiting for — and every
        // action after the setting was changed was never answered.
        if let eventMonitor { NSEvent.removeMonitor(eventMonitor) }
        eventMonitor = nil
        source.cancel()
        waiting.forEach { $0.link.close() }
        waiting = []
    }

    /// The state has been rebuilt: everybody waiting on it hears now.
    func stateChanged() {
        guard !waiting.isEmpty else { return }
        let version = sharing.bridge.version
        let ready = waiting.filter { version > $0.after }
        waiting.removeAll { version > $0.after }
        ready.forEach { Self.send(on: $0.link, "200 OK", "application/json", Data("{\"version\":\(version)}".utf8)) }
    }

    // MARK: - Connections

    /// One caller, for the length of one request.
    private final class Link {
        let io: DispatchIO
        let cameOverLoopback: Bool
        var buffer = Data()
        var asked = false
        var isOpen = true

        init(descriptor: Int32, cameOverLoopback: Bool) {
            self.cameOverLoopback = cameOverLoopback
            io = DispatchIO(type: .stream, fileDescriptor: descriptor, queue: .main) { _ in Darwin.close(descriptor) }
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
            var yes: Int32 = 1
            setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout<Int32>.size))
            _ = fcntl(descriptor, F_SETFL, fcntl(descriptor, F_GETFL) | O_NONBLOCK)

            let link = Link(descriptor: descriptor, cameOverLoopback: Self.isLoopback(storage))
            // A request that never finishes arriving is not kept company.
            DispatchQueue.main.asyncAfter(deadline: .now() + 20) {
                if !link.asked { link.close() }
            }
            link.io.read(offset: 0, length: Int.max, queue: .main) { [weak self] done, data, error in
                MainActor.assumeIsolated {
                    guard let self, link.isOpen else { return }
                    if !link.asked {
                        if let data, !data.isEmpty { link.buffer.append(contentsOf: data) }
                        if let request = Request(link.buffer) {
                            link.asked = true
                            link.buffer = Data()
                            self.respond(to: request, on: link)
                        } else if link.buffer.count > 8 << 20 {
                            return link.close()
                        }
                    }
                    // Hung up — before asking, or while waiting to be told
                    // of a change.
                    if done, error != 0 || (data?.isEmpty ?? true) {
                        let wasWaiting = self.waiting.contains { $0.link === link }
                        self.waiting.removeAll { $0.link === link }
                        if wasWaiting || !link.asked || error != 0 { link.close() }
                    }
                }
            }
        }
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
        _ status: String, _ type: String, _ body: Data, headers: [String] = []
    ) {
        guard link.isOpen else { return }
        var head = "HTTP/1.1 \(status)\r\n"
        head += "Content-Type: \(type)\r\n"
        head += "Content-Length: \(body.count)\r\n"
        head += "Cache-Control: no-store\r\n"
        head += "X-Content-Type-Options: nosniff\r\n"
        head += "X-Frame-Options: DENY\r\n"
        head += "Referrer-Policy: no-referrer\r\n"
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
        func send(_ status: String, _ type: String, _ body: Data, headers: [String] = []) {
            Self.send(on: link, status, type, body, headers: headers)
        }
        func json(_ text: String, status: String = "200 OK", headers: [String] = []) {
            send(status, "application/json", Data(text.utf8), headers: headers)
        }
        func redirect(_ path: String) {
            send("303 See Other", "text/plain", Data(), headers: ["Location: \(path)"])
        }

        let host = request.headers["host"] ?? ""
        let isLocal = link.cameOverLoopback
            && (host == "127.0.0.1:\(port)" || host == "localhost:\(port)")

        // A browser says where a request was made from. One made from some
        // other page — a form on a site that guessed this address — is not
        // ours, cookie or no cookie.
        if request.method != "GET", let origin = request.headers["origin"], origin != "http://\(host)" {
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

        var cookie: [String] = []
        if !isLocal {
            guard reach == .network else {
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
                return send("200 OK", page.type, page.data)

            case ("POST", "/pair"):
                let body = (try? JSONSerialization.jsonObject(with: request.body)) as? [String: Any] ?? [:]
                let code = body["code"] as? String ?? ""
                switch sharing.redeem(code: code, deviceName: body["name"] as? String ?? "") {
                case .paired(let token):
                    return json("{\"ok\":true}", headers: [WebSharing.cookieHeader(token)])
                case .refused(let why):
                    return json(WebHost.reply(error: why), status: "403 Forbidden")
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
                return json("{\"ok\":false,\"error\":\"This device has not been added.\"}", status: "401 Unauthorized")
            }
            sharing.sawDevice(known)
            if request.method == "POST", request.path == "/api/handoff" {
                return json("{\"code\":\"\(sharing.handoff(for: known) ?? "")\"}")
            }
            // Opening the page pushes the cookie's end date out again, so a
            // device in use is never asked twice and one put in a drawer for
            // a year is.
            if request.path == "/" { cookie = [WebSharing.cookieHeader(token)] }
        } else if request.path == "/pair" {
            return redirect("/")
        }

        let bridge = sharing.bridge

        switch (request.method, request.path) {
        case ("GET", "/api/version"):
            // `?after=12` is a question that waits for its answer: nothing
            // comes back until there is a version past 12, or 25 seconds have
            // gone by. A page across a network is then told the moment
            // something changes, without asking four times a second.
            guard let after = request.query["after"].flatMap(Int.init), bridge.version <= after else {
                return json("{\"version\":\(bridge.version)}")
            }
            waitSerial += 1
            let serial = waitSerial
            waiting.append(Waiter(serial: serial, after: after, link: link))
            if waiting.count > 64 { waiting.removeFirst().link.close() }
            DispatchQueue.main.asyncAfter(deadline: .now() + 25) { [weak self] in
                guard let self, let index = self.waiting.firstIndex(where: { $0.serial == serial }) else { return }
                self.waiting.remove(at: index)
                json("{\"version\":\(self.sharing.bridge.version)}")
            }

        case ("GET", "/api/state"):
            json(bridge.stateJSON)

        case ("POST", "/api/call"):
            guard let body = try? JSONSerialization.jsonObject(with: request.body) as? [String: Any],
                  let action = body["action"] as? String else {
                return json(WebHost.reply(error: "Not an action."), status: "400 Bad Request")
            }
            let reply: String
            do {
                reply = WebHost.reply(result: try bridge.perform(action, body["args"] as? [String: Any] ?? [:]))
            } catch {
                reply = WebHost.reply(error: error.localizedDescription)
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

    private struct Waiter {
        var serial: Int
        var after: Int
        var link: Link
    }

    /// As much of HTTP as a page and a test script speak.
    private struct Request {
        var method: String
        var path: String
        var query: [String: String] = [:]
        var headers: [String: String] = [:]
        var body: Data

        /// Nil until the whole request has arrived.
        init?(_ data: Data) {
            guard let headEnd = data.range(of: Data("\r\n\r\n".utf8)) else { return nil }
            let lines = String(decoding: data[..<headEnd.lowerBound], as: UTF8.self)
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

            let length = Int(headers["content-length"] ?? "") ?? 0
            let available = data.count - data.distance(from: data.startIndex, to: headEnd.upperBound)
            guard length >= 0, available >= length else { return nil }
            body = data.subdata(in: headEnd.upperBound..<data.index(headEnd.upperBound, offsetBy: length))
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
