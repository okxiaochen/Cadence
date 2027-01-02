import Foundation
import Observation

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

    typealias Device = DeviceLedger.Device
    typealias Pairing = DeviceLedger.Pairing
    typealias Address = LocalAddresses.Address

    enum Redemption {
        case paired(token: String)
        case refused(String)
    }

    static let cookieName = "cadence_device"
    /// Port 8790 unless a scratch run says otherwise. Fixed, because the
    /// address is something people put on a home screen.
    nonisolated static let defaultPort: UInt16 = 8790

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
        bridge.onServe = { [weak self, weak bridge] in bridge.map { self?.server?.stateChanged($0) } }
        return bridge
    }()

    /// The view each device has open, on a server: most recently used last.
    @ObservationIgnored private var views: [(device: String, bridge: WebBridge)] = []
    private static let mostViews = 8

    /// What a device sees and does.
    ///
    /// From a Mac that is the window itself: an iPad in the next room is the
    /// same desk. A server has no window. Which list is showing, what is
    /// selected and which task is open are then each device's own — a phone
    /// going to another list must not turn the page on an iPad — and so is
    /// undo. The tasks are the same ones: every model here is on one database
    /// and hears of what the others write.
    func bridge(for device: Device?) -> WebBridge {
        guard ledger != nil, let device else { return bridge }
        if let index = views.firstIndex(where: { $0.device == device.id }) {
            let view = views.remove(at: index)
            views.append(view)
            return view.bridge
        }
        let own = AppModel(database: model.database)
        own.undoManager = UndoManager()
        let bridge = WebBridge(model: own, preferences: preferences, isOneDevices: true)
        bridge.onServe = { [weak self, weak bridge] in bridge.map { self?.server?.stateChanged($0) } }
        views.append((device.id, bridge))
        // The one unused longest is let go. If it comes back it starts at Today.
        if views.count > Self.mostViews { views.removeFirst() }
        return bridge
    }

    /// Where the list is when this is a server's rather than a Mac's. See
    /// `DeviceLedger`.
    @ObservationIgnored private let ledger: DeviceLedger?
    @ObservationIgnored private let listensBeyondLoopback: Bool
    /// `https://…`, for a server on the internet. See `WebServer.Reach`.
    @ObservationIgnored private let address: String?
    /// Something worth a line in a server's log.
    @ObservationIgnored var note: (String) -> Void = { _ in } { didSet { agents?.note = note; widgets?.note = note; push?.note = note } }
    /// The AIs, where they can come in at all: on a server the internet can
    /// find. They call from somebody else's machines, and are sent to and fro
    /// between addresses, so it needs one, and HTTPS.
    @ObservationIgnored let agents: AgentAccess?
    /// The widgets, on the same terms: a phone is not always at home.
    @ObservationIgnored let widgets: WidgetAccess?
    /// Notifications, on the same terms: a browser only takes them over HTTPS.
    @ObservationIgnored let push: PushAccess?

    /// The page as a server offers it. Nobody is let in for being on the same
    /// machine: on a Mac that is the person at the keyboard, and on a shared
    /// Linux box it is everybody with an account there.
    init(
        model: AppModel, preferences: Preferences, ledger: DeviceLedger,
        port: UInt16, listensBeyondLoopback: Bool, address: String? = nil
    ) {
        self.model = model
        self.preferences = preferences
        self.defaults = .forCadence
        self.ledger = ledger
        self.port = port
        self.listensBeyondLoopback = listensBeyondLoopback
        self.address = address
        agents = address.map { AgentAccess(ledger: ledger, address: $0) }
        widgets = address.map { _ in WidgetAccess(ledger: ledger, database: model.database) }
        push = address.map { _ in PushAccess(ledger: ledger, database: model.database) }
        access = .network
        SharedCalendar.shared.open(besideDatabaseAt: ledger.file)
        reload()
        SharedCalendar.shared.keepOnly(Set(devices.map(\.id)))
        restart()
    }

    /// For the Macs that keep a copy of what this server has. Not offered by
    /// a Mac: one that follows a server is not one to follow.
    @ObservationIgnored private(set) lazy var sync: SyncHub? = {
        guard ledger != nil else { return nil }
        let hub = SyncHub(model: model)
        hub.onChange = { [weak self] in self?.server?.syncChanged() }
        return hub
    }()

    init(model: AppModel, preferences: Preferences, defaults: UserDefaults = .standard) {
        ledger = nil
        agents = nil
        widgets = nil
        push = nil
        listensBeyondLoopback = true
        address = nil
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
            let reach: WebServer.Reach = if ledger != nil {
                .server(beyondLoopback: listensBeyondLoopback, address: address)
            } else {
                access == .network ? .network : .thisMac
            }
            server = try WebServer(port: port, reach: reach, sharing: self)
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
    #if os(macOS)
    @ObservationIgnored var debugSync: SyncEngine?
    #endif
    @ObservationIgnored var debugInspect: WebServer.Inspect? { didSet { server?.inspect = debugInspect } }
    #endif

    /// An app nobody is looking at is slowed down by the system, and to an
    /// iPad that is a Mac taking seconds over every tap. While a device is
    /// talking to it Cadence asks not to be — and stops asking two minutes
    /// after the last one went quiet. An open page asks again every 25
    /// seconds, so "quiet" means closed.
    func heardFromAnotherDevice() {
        #if os(macOS)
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
        #endif
    }

    // MARK: - Devices

    /// What another process has done to the list since it was last looked at.
    private func reload() {
        guard let ledger else { return }
        let contents = ledger.read()
        if contents.devices != devices {
            devices = contents.devices
            reindex()
            SharedCalendar.shared.keepOnly(Set(devices.map(\.id)))
        }
        if contents.pairing != pairing { pairing = contents.pairing }
    }

    /// Everything that changes the list goes through here, so that on a
    /// server it changes what is there now and not what was there earlier.
    private func changing<T>(_ work: () -> T) -> T {
        guard let ledger else { return work() }
        return ledger.locked {
            reload()
            let before = ledger.read()
            let result = work()
            var after = before
            after.devices = devices
            after.pairing = pairing
            // Only when something changed: a stranger may ask as often as they
            // like, and should not be writing to the disk by doing it.
            if after != before { try? ledger.write(after) }
            return result
        }
    }

    func device(holding token: String) -> Device? {
        reload()
        guard let id = hashes[DeviceLedger.hash(token)] else { return nil }
        return devices.first { $0.id == id }
    }

    /// Notes that a device was here. Written down at most every ten minutes:
    /// a page asks for something every few seconds, and each write to
    /// preferences is heard by everything that watches them.
    func sawDevice(_ device: Device) {
        let now = Date()
        guard now >= saveSeenAfter[device.id, default: .distantPast] else { return }
        changing {
            guard let index = devices.firstIndex(where: { $0.id == device.id }) else { return }
            saveSeenAfter[device.id] = now.addingTimeInterval(600)
            devices[index].lastSeen = now
            save()
        }
    }

    func remove(_ device: Device) {
        changing {
            handoffCodes[device.id] = nil
            devices.removeAll { $0.id == device.id }
            if ledger != nil { SharedCalendar.shared.keepOnly(Set(devices.map(\.id))) }
            reindex()
            save()
        }
    }

    private func reindex() {
        hashes = Dictionary(devices.map { ($0.hash, $0.id) }, uniquingKeysWith: { first, _ in first })
    }

    private func save() {
        guard ledger == nil else { return }
        if let data = try? JSONEncoder().encode(devices) { defaults.set(data, forKey: Key.devices) }
    }

    // MARK: - Adding one

    /// Starts offering a code, replacing any that was on offer.
    @discardableResult
    func beginPairing(lasting seconds: TimeInterval = 600) -> Pairing {
        let pairing = Pairing.make(lasting: seconds)
        changing { self.pairing = pairing }
        // Gone from the panel when it stops working, not when somebody next
        // looks.
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds + 0.5) { [weak self] in
            guard let self, let current = self.pairing, current.expires <= Date() else { return }
            self.pairing = nil
        }
        return pairing
    }

    func cancelPairing() { changing { pairing = nil } }

    func redeem(code: String, deviceName: String) -> Redemption {
        changing { redeemed(code: code, deviceName: deviceName) }
    }

    /// Where a code comes from, for somebody who needs another.
    private var askForAnother: String {
        ledger == nil
            ? "Ask for a new one in Settings › Devices on the Mac."
            : "Run `cadence device add` on the server for a new one."
    }

    private func redeemed(code: String, deviceName: String) -> Redemption {
        let code = code.filter { !$0.isWhitespace }

        // A device vouching for its own Home Screen. Looked for first, and
        // spent whether or not anything else is on offer.
        if !code.isEmpty, let index = devices.firstIndex(where: { $0.handoff == DeviceLedger.hash(code) }) {
            handoffCodes[devices[index].id] = nil
            devices[index].handoff = nil
            return .paired(token: add(named: deviceName))
        }

        if let current = pairing, current.expires <= Date() { pairing = nil }
        guard var current = pairing else {
            return .refused("No code is waiting. \(askForAnother)")
        }
        guard !code.isEmpty, DeviceLedger.hash(code) == DeviceLedger.hash(current.secret) || code == current.digits else {
            // Six digits are a million guesses; five are allowed. Only
            // something that could have been a guess at them is counted: a
            // Home Screen icon presenting the long code it was made with,
            // long after that code was spent, is not somebody guessing — and
            // would otherwise use up the five on every launch.
            guard code.count <= 8 else { return .refused("That code has already been used.") }
            // The digits are what can be guessed, so they are what goes. The
            // link stays good: on the internet anybody can use up five tries,
            // and that must not be a way of keeping the owner out.
            if current.digits != nil {
                current.misses += 1
                if current.misses >= 5 { current.digits = nil }
                pairing = current
            }
            return .refused(current.digits == nil
                ? "Too many wrong codes, so the digits have stopped working. The link still does. \(askForAnother)"
                : "That is not the code it is showing.")
        }
        // One code, one device.
        pairing = nil
        return .paired(token: add(named: deviceName))
    }

    private func add(named deviceName: String) -> String {
        let token = DeviceLedger.randomToken(bytes: 32)
        let name = deviceName.trimmingCharacters(in: .whitespacesAndNewlines)
            .filter { !$0.isNewline }
        devices.append(Device(
            id: UUID().uuidString,
            name: name.isEmpty ? "Browser" : String(name.prefix(40)),
            hash: DeviceLedger.hash(token),
            added: Date(),
            lastSeen: Date()
        ))
        reindex()
        save()
        note("Added \(devices[devices.count - 1].name).")
        return token
    }

    // MARK: - Asked for from another device

    /// The list as a device that is on it may see and change it, on a server.
    ///
    /// `cadence device` in a shell is one way to it and a poor one to have to
    /// use: the person adding a phone is at their Mac, which is already in. So
    /// Settings › Devices there asks for these. It gives a device nothing it
    /// lacked — one that is in can let in another already (`handoff`).
    struct Listing: Codable, Equatable {
        struct Entry: Codable, Equatable, Identifiable {
            var id: String
            var name: String
            var added: Date
            var lastSeen: Date
        }
        /// Where to send a new device, if the server has been told.
        var address: String?
        /// Which of them is asking.
        var you: String
        var devices: [Entry]
        var isOffering: Bool
        /// Where an AI is pointed, and which are in. Nil from a server that
        /// is not on the internet, or is older than this.
        var mcp: String?
        var agents: [Entry]?
        /// Where a phone sets its widget up, and which have one. Nil likewise.
        var widgetPage: String?
        var widgets: [Entry]?
    }

    /// Whether late work is shown, wherever these tasks are.
    var showsOverdue: Bool { preferences.showsOverdue }

    /// Everything the tasks have, for whichever is asking.
    var database: AppDatabase { model.database }

    /// Nil on a Mac, whose list is its own settings panel's.
    func listing(for device: Device) -> Listing? {
        guard ledger != nil else { return nil }
        reload()
        return Listing(
            address: address, you: device.id,
            devices: devices.map { .init(id: $0.id, name: $0.name, added: $0.added, lastSeen: $0.lastSeen) },
            isOffering: pairing.map { $0.expires > Date() } ?? false,
            mcp: agents?.resource,
            agents: agents?.agents.map { .init(id: $0.id, name: $0.name, added: $0.added, lastSeen: $0.lastSeen) },
            widgetPage: widgets == nil ? nil : address.map { $0 + "/widget" },
            widgets: widgets?.widgets.map { .init(id: $0.id, name: $0.name, added: $0.added, lastSeen: $0.lastSeen) }
        )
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
        changing {
            guard let index = devices.firstIndex(where: { $0.id == device.id }) else { return nil }
            if let code = handoffCodes[device.id], devices[index].handoff == DeviceLedger.hash(code) { return code }
            let code = DeviceLedger.randomToken(bytes: 24)
            handoffCodes[device.id] = code
            devices[index].handoff = DeviceLedger.hash(code)
            save()
            return code
        }
    }

    /// Whether this is a handoff code that would still work.
    func isHandoff(_ code: String) -> Bool {
        !code.isEmpty && devices.contains { $0.handoff == DeviceLedger.hash(code) }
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
    ///
    /// `Secure` where the page is only ever on HTTPS. It cannot be said
    /// otherwise: a browser throws away a cookie marked so that came over HTTP.
    static func cookieHeader(_ token: String, secure: Bool = false) -> String {
        "Set-Cookie: \(cookieName)=\(token); Max-Age=34560000; Path=/; HttpOnly; SameSite=Strict"
            + (secure ? "; Secure" : "")
    }

    // MARK: - Where this Mac is

    /// The names a device could use for this Mac, best first.
    var addresses: [Address] { LocalAddresses.all() }

    /// No dots: see `WebInterface.Key`.
    private enum Key {
        static let access = "webAccess"
        static let devices = "webDevices"
    }
}
