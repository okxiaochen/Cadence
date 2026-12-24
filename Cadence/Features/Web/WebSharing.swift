import AppKit
import CryptoKit
import Observation
import SystemConfiguration

/// Who may open Cadence in a browser, and how they came to be allowed.
///
/// **There is no password.** A password is something to remember, and the
/// people this is for have said they will not. A device is *added* instead:
/// the Mac shows a code — as a QR picture and as six digits — the device
/// presents it once, and is handed a cookie that is its own from then on.
/// What the Mac keeps is a list of devices with a name and a date beside
/// each, and a Remove button. Losing an iPad is one click, not a new password
/// typed into everything else.
///
/// What it keeps of each device is a hash. The list is in preferences, which
/// are a readable file, and a file that held the cookies themselves would be
/// a file that let anybody who read it in.
///
/// The setting has no mirrored copy anywhere and no "is it running" flag: the
/// listener is rebuilt from `access` whenever that changes, and what the panel
/// shows is what the listener said.
@MainActor
@Observable
final class WebSharing {
    enum Access: String, CaseIterable {
        /// A browser on this Mac. The port is not open to anything else.
        case thisMac
        /// And the devices that have been added.
        case network
    }

    struct Device: Codable, Identifiable, Equatable {
        var id: String
        var name: String
        var hash: String
        var added: Date
        var lastSeen: Date
        /// The hash of a code this device may hand to one other place — in
        /// practice its own Home Screen. See `handoff(for:)`.
        var handoff: String?
    }

    struct Pairing: Equatable {
        /// What the link carries. Long, because nobody types it.
        var secret: String
        /// What is typed instead when there is no camera to point. Short, so
        /// it gets a handful of guesses and no more; absent from a link made
        /// to last longer than somebody would stand at the Mac reading digits.
        var digits: String?
        var expires: Date
        var misses = 0
    }

    struct Address: Identifiable, Equatable {
        var host: String
        var label: String
        var id: String { host }
    }

    enum Redemption {
        case paired(token: String)
        case refused(String)
    }

    static let cookieName = "cadence_device"
    /// Port 8790 unless a scratch run says otherwise. Fixed, because the
    /// address is something people put on a home screen.
    static let defaultPort: UInt16 = 8790

    var access: Access {
        didSet {
            guard access != oldValue else { return }
            defaults.set(access.rawValue, forKey: Key.access)
            if access == .thisMac { pairing = nil }
            restart()
        }
    }

    private(set) var devices: [Device] = []
    private(set) var pairing: Pairing?
    /// Why the page cannot be reached, when it cannot.
    private(set) var problem: String?
    let port: UInt16

    @ObservationIgnored private let model: AppModel
    @ObservationIgnored private let preferences: Preferences
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var server: WebServer?
    @ObservationIgnored private var hashes: [String: String] = [:]
    @ObservationIgnored private var saveSeenAfter: [String: Date] = [:]
    /// The handoff codes themselves, by device, for as long as this run
    /// lasts. Only their hashes are written down.
    @ObservationIgnored private var handoffCodes: [String: String] = [:]
    @ObservationIgnored private var awake: (any NSObjectProtocol)?
    @ObservationIgnored private var awakeSerial = 0

    /// Built the first time anything asks for the page, and shared by the
    /// window and the server after that. An installed copy nobody opens in a
    /// browser never builds a snapshot for one.
    @ObservationIgnored private(set) lazy var bridge: WebBridge = {
        let bridge = WebBridge(model: model, preferences: preferences)
        bridge.onServe = { [weak self] in self?.server?.stateChanged() }
        return bridge
    }()

    init(model: AppModel, preferences: Preferences, defaults: UserDefaults = .standard) {
        self.model = model
        self.preferences = preferences
        self.defaults = defaults
        let environment = ProcessInfo.processInfo.environment
        port = environment["CADENCE_WEB_PORT"].flatMap(UInt16.init) ?? Self.defaultPort
        access = Access(rawValue: defaults.string(forKey: Key.access) ?? "") ?? .thisMac

        if let data = defaults.data(forKey: Key.devices),
           let stored = try? JSONDecoder().decode([Device].self, from: data) {
            devices = stored
        }
        reindex()

        // A test run is not somebody wanting a browser, and the app it runs
        // inside would otherwise be a second listener on the real one's port.
        guard environment["XCTestConfigurationFilePath"] == nil else { return }
        restart()
    }

    // MARK: - The listener

    private func restart() {
        server?.stop()
        server = nil
        problem = nil
        do {
            server = try WebServer(port: port, reach: access == .network ? .network : .thisMac, sharing: self)
            #if DEBUG
            server?.evaluate = debugEvaluate
            server?.inspect = debugInspect
            #endif
        } catch {
            problem = "Port \(port) could not be opened: \(error.localizedDescription)"
        }
    }

    #if DEBUG
    /// The window lends the server its web view, for `/debug/…`.
    @ObservationIgnored var debugEvaluate: WebServer.Evaluate? { didSet { server?.evaluate = debugEvaluate } }
    @ObservationIgnored var debugInspect: WebServer.Inspect? { didSet { server?.inspect = debugInspect } }
    #endif

    /// An app nobody is looking at is slowed down by the system, and to an
    /// iPad that is a Mac taking seconds over every tap. While a device is
    /// talking to it Cadence asks not to be — and stops asking two minutes
    /// after the last one went quiet. An open page asks again every 25
    /// seconds, so "quiet" means closed.
    func heardFromAnotherDevice() {
        if awake == nil {
            awake = ProcessInfo.processInfo.beginActivity(
                options: .userInitiatedAllowingIdleSystemSleep,
                reason: "A device has Cadence open in a browser"
            )
        }
        awakeSerial += 1
        let serial = awakeSerial
        DispatchQueue.main.asyncAfter(deadline: .now() + 120) { [weak self] in
            guard let self, self.awakeSerial == serial, let awake = self.awake else { return }
            ProcessInfo.processInfo.endActivity(awake)
            self.awake = nil
        }
    }

    // MARK: - Devices

    func device(holding token: String) -> Device? {
        guard let id = hashes[Self.hash(token)] else { return nil }
        return devices.first { $0.id == id }
    }

    /// Notes that a device was here. Written down at most every ten minutes:
    /// a page asks for something every few seconds, and each write to
    /// preferences is heard by everything that watches them.
    func sawDevice(_ device: Device) {
        let now = Date()
        guard let index = devices.firstIndex(where: { $0.id == device.id }) else { return }
        guard now >= saveSeenAfter[device.id, default: .distantPast] else { return }
        saveSeenAfter[device.id] = now.addingTimeInterval(600)
        devices[index].lastSeen = now
        save()
    }

    func remove(_ device: Device) {
        handoffCodes[device.id] = nil
        devices.removeAll { $0.id == device.id }
        reindex()
        save()
    }

    private func reindex() {
        hashes = Dictionary(devices.map { ($0.hash, $0.id) }, uniquingKeysWith: { first, _ in first })
    }

    private func save() {
        if let data = try? JSONEncoder().encode(devices) { defaults.set(data, forKey: Key.devices) }
    }

    // MARK: - Adding one

    /// Starts offering a code, replacing any that was on offer.
    @discardableResult
    func beginPairing(lasting seconds: TimeInterval = 600) -> Pairing {
        let digits = seconds <= 600
            ? String(format: "%06d", Int.random(in: 0..<1_000_000))
            : nil
        let pairing = Pairing(
            secret: Self.randomToken(bytes: 24),
            digits: digits,
            expires: Date().addingTimeInterval(seconds)
        )
        self.pairing = pairing
        // Gone from the panel when it stops working, not when somebody next
        // looks.
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds + 0.5) { [weak self] in
            guard let self, let current = self.pairing, current.expires <= Date() else { return }
            self.pairing = nil
        }
        return pairing
    }

    func cancelPairing() { pairing = nil }

    func redeem(code: String, deviceName: String) -> Redemption {
        let code = code.filter { !$0.isWhitespace }

        // A device vouching for its own Home Screen. Looked for first, and
        // spent whether or not anything else is on offer.
        if !code.isEmpty, let index = devices.firstIndex(where: { $0.handoff == Self.hash(code) }) {
            handoffCodes[devices[index].id] = nil
            devices[index].handoff = nil
            return .paired(token: add(named: deviceName))
        }

        if let current = pairing, current.expires <= Date() { pairing = nil }
        guard var current = pairing else {
            return .refused("No code is waiting on the Mac. Ask for a new one in Settings › Devices.")
        }
        guard !code.isEmpty, code == current.secret || code == current.digits else {
            // Six digits are a million guesses; five are allowed. Only
            // something that could have been a guess at them is counted: a
            // Home Screen icon presenting the long code it was made with,
            // long after that code was spent, is not somebody guessing — and
            // would otherwise use up the five on every launch.
            guard code.count <= 8 else { return .refused("That code has already been used.") }
            current.misses += 1
            pairing = current.misses >= 5 ? nil : current
            return .refused(current.misses >= 5
                ? "Too many wrong codes. Ask the Mac for a new one."
                : "That is not the code the Mac is showing.")
        }
        // One code, one device.
        pairing = nil
        return .paired(token: add(named: deviceName))
    }

    private func add(named deviceName: String) -> String {
        let token = Self.randomToken(bytes: 32)
        let name = deviceName.trimmingCharacters(in: .whitespacesAndNewlines)
            .filter { !$0.isNewline }
        devices.append(Device(
            id: UUID().uuidString,
            name: name.isEmpty ? "Browser" : String(name.prefix(40)),
            hash: Self.hash(token),
            added: Date(),
            lastSeen: Date()
        ))
        reindex()
        save()
        return token
    }

    // MARK: - From the browser to the Home Screen

    /// A code this device can pass to its own Home Screen icon.
    ///
    /// On iOS a page added to the Home Screen is a separate browser as far as
    /// cookies go: it arrives as a device nobody has added, and asked for a
    /// second code — from a Mac that may be in another room — for what the
    /// person holding it considers the same iPad. So a device that is already
    /// in may vouch for one more. The page asks for this code and puts it in
    /// the web app manifest's `start_url`; the icon made from that manifest
    /// opens on the pairing page carrying it, and is added without a word.
    ///
    /// One at a time per device, good once, and gone with the device. The
    /// same code is handed back for as long as this run lasts, so reloading
    /// the page does not quietly kill the code an icon was just made with.
    func handoff(for device: Device) -> String? {
        guard let index = devices.firstIndex(where: { $0.id == device.id }) else { return nil }
        if let code = handoffCodes[device.id], devices[index].handoff == Self.hash(code) { return code }
        let code = Self.randomToken(bytes: 24)
        handoffCodes[device.id] = code
        devices[index].handoff = Self.hash(code)
        save()
        return code
    }

    /// Whether this is a handoff code that would still work.
    func isHandoff(_ code: String) -> Bool {
        !code.isEmpty && devices.contains { $0.handoff == Self.hash(code) }
    }

    func pairingLink(host: String, pairing: Pairing) -> String {
        // After a `#`, which a browser keeps to itself: the code is not sent
        // when the link is merely fetched — by a message preview, say — and
        // is in nobody's log. The page presents it when its button is pressed.
        "http://\(host):\(port)/pair#\(pairing.secret)"
    }

    /// 400 days is as long as a browser will hold one, and opening the page
    /// starts it again. `HttpOnly` keeps it from scripts; `SameSite=Strict`
    /// keeps it off requests another site makes.
    static func cookieHeader(_ token: String) -> String {
        "Set-Cookie: \(cookieName)=\(token); Max-Age=34560000; Path=/; HttpOnly; SameSite=Strict"
    }

    // MARK: - Where this Mac is

    /// The names a device could use for this Mac, best first.
    var addresses: [Address] {
        var found: [Address] = []
        var seen = Set<String>()
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0 else { return [] }
        defer { freeifaddrs(list) }

        var local: [Address] = []
        var cursor = list
        while let entry = cursor {
            defer { cursor = entry.pointee.ifa_next }
            let flags = Int32(entry.pointee.ifa_flags)
            guard flags & IFF_UP != 0, flags & IFF_LOOPBACK == 0,
                  let address = entry.pointee.ifa_addr, address.pointee.sa_family == UInt8(AF_INET)
            else { continue }
            var name = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(address, socklen_t(address.pointee.sa_len), &name, socklen_t(name.count),
                              nil, 0, NI_NUMERICHOST) == 0 else { continue }
            let host = String(cString: name)
            guard seen.insert(host).inserted, !host.hasPrefix("169.254.") else { continue }

            // 100.64.0.0/10 is the range Tailscale hands out. It is the one
            // address that is the same at home and away, so it goes first.
            let parts = host.split(separator: ".").compactMap { Int($0) }
            if parts.count == 4, parts[0] == 100, (64...127).contains(parts[1]) {
                found.append(Address(host: host, label: "Tailscale — works away from home"))
            } else {
                local.append(Address(host: host, label: "This network"))
            }
        }
        if let name = SCDynamicStoreCopyLocalHostName(nil) as String?, !local.isEmpty {
            found.append(Address(host: "\(name).local", label: "This network, by name"))
        }
        return found + local
    }

    // MARK: - Randomness

    private static func randomToken(bytes count: Int) -> String {
        var bytes = [UInt8](repeating: 0, count: count)
        _ = SecRandomCopyBytes(kSecRandomDefault, count, &bytes)
        return Data(bytes).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    private static func hash(_ token: String) -> String {
        SHA256.hash(data: Data(token.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// No dots: see `WebInterface.Key`.
    private enum Key {
        static let access = "webAccess"
        static let devices = "webDevices"
    }
}
