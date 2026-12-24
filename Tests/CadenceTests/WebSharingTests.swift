import XCTest
@testable import Cadence

/// Who gets in, decided without a socket: the listener only ever asks
/// `WebSharing` these questions, and `scripts/web-test.sh devices` asks them
/// over the network. These run on every release; that needs a running copy.
@MainActor
final class WebSharingTests: XCTestCase {
    private var suite = ""
    private var defaults: UserDefaults!
    private var sharing: WebSharing!

    override func setUp() async throws {
        (suite, defaults) = ScratchDefaults.make("CadenceTests-sharing")
        sharing = try make()
    }

    override func tearDown() async throws {
        sharing = nil
        defaults = nil
        if !suite.isEmpty { ScratchDefaults.remove(suite) }
    }

    private func make() throws -> WebSharing {
        WebSharing(
            model: AppModel(database: try AppDatabase.inMemory()),
            preferences: Preferences(defaults: defaults),
            defaults: defaults
        )
    }

    private func token(_ redemption: WebSharing.Redemption) -> String? {
        if case .paired(let token) = redemption { return token }
        return nil
    }

    /// Guards the build, not the code: the page is a folder copied into the
    /// app, and nothing else would notice if it were not. The symptom would
    /// be a shipped release whose window is empty.
    func testThePageIsInsideTheAppBeingTested() throws {
        let index = try XCTUnwrap(WebAssets.file(at: "index.html"), "no WebUI/index.html in the app")
        let html = String(decoding: index.data, as: UTF8.self)
        let named = html.components(separatedBy: "\"").filter { $0.hasSuffix(".js") || $0.hasSuffix(".css") || $0.hasSuffix(".png") }
        XCTAssertGreaterThan(named.count, 8, "the page names fewer files than it has")
        for file in named + ["pair.html"] {
            XCTAssertNotNil(WebAssets.file(at: file), "the page asks for \(file), and it is not in the app")
        }
    }

    func testNothingOutsideThePageIsServed() {
        XCTAssertNil(WebAssets.file(at: "../Info.plist"))
        XCTAssertNil(WebAssets.file(at: "/js/../../Info.plist"))
    }

    /// The default is the one that opens nothing to anybody.
    func testItStartsOutForThisMacOnly() {
        XCTAssertEqual(sharing.access, .thisMac)
        XCTAssertTrue(sharing.devices.isEmpty)
    }

    func testWithNoCodeOnOfferNothingPairs() {
        XCTAssertNil(token(sharing.redeem(code: "123456", deviceName: "iPad")))
        XCTAssertNil(token(sharing.redeem(code: "", deviceName: "iPad")))
        XCTAssertTrue(sharing.devices.isEmpty)
    }

    func testACodeAddsOneDeviceAndIsThenSpent() throws {
        let offered = sharing.beginPairing()
        let first = try XCTUnwrap(token(sharing.redeem(code: offered.secret, deviceName: "iPad · Safari")))

        XCTAssertEqual(sharing.devices.map(\.name), ["iPad · Safari"])
        XCTAssertEqual(sharing.device(holding: first)?.name, "iPad · Safari")
        XCTAssertNil(sharing.pairing, "the code is still on offer after being used")
        XCTAssertNil(token(sharing.redeem(code: offered.secret, deviceName: "Somebody else")))
        XCTAssertEqual(sharing.devices.count, 1)
    }

    /// Typed with the space the panel shows it with.
    func testTheDigitsWorkAsTyped() throws {
        let offered = sharing.beginPairing()
        let digits = try XCTUnwrap(offered.digits)
        XCTAssertEqual(digits.count, 6)
        let typed = digits.prefix(3) + " " + digits.suffix(3)
        XCTAssertNotNil(token(sharing.redeem(code: String(typed), deviceName: "")))
        XCTAssertEqual(sharing.devices.first?.name, "Browser", "a device that gives no name still gets one")
    }

    /// A million possibilities is only safe while guesses are counted.
    func testFiveWrongGuessesEndTheOffer() throws {
        let offered = sharing.beginPairing()
        let digits = try XCTUnwrap(offered.digits)
        let wrong = digits == "000000" ? "111111" : "000000"
        for _ in 0..<5 { XCTAssertNil(token(sharing.redeem(code: wrong, deviceName: "x"))) }
        XCTAssertNil(sharing.pairing)
        XCTAssertNil(token(sharing.redeem(code: digits, deviceName: "x")), "the right digits worked after five wrong ones")
    }

    /// A link made to last a day has nothing short enough to guess.
    func testALongLivedCodeHasNoDigits() {
        XCTAssertNil(sharing.beginPairing(lasting: 86_400).digits)
    }

    func testAnExpiredCodeIsRefused() {
        let offered = sharing.beginPairing(lasting: -1)
        XCTAssertNil(token(sharing.redeem(code: offered.secret, deviceName: "x")))
    }

    func testARemovedDeviceIsNoLongerKnown() throws {
        let offered = sharing.beginPairing()
        let held = try XCTUnwrap(token(sharing.redeem(code: offered.secret, deviceName: "iPad")))
        sharing.remove(try XCTUnwrap(sharing.devices.first))
        XCTAssertNil(sharing.device(holding: held))
    }

    /// What is written down must not be what lets a device in: preferences
    /// are a file anybody at the Mac can read.
    func testOnlyAHashIsKept() throws {
        let offered = sharing.beginPairing()
        let held = try XCTUnwrap(token(sharing.redeem(code: offered.secret, deviceName: "iPad")))
        let stored = String(decoding: try XCTUnwrap(defaults.data(forKey: "webDevices")), as: UTF8.self)
        XCTAssertFalse(stored.contains(held))

        // And it is enough to know the device again after a restart.
        let again = try make()
        XCTAssertEqual(again.device(holding: held)?.name, "iPad")
        XCTAssertNil(again.device(holding: held + "x"))
    }

    func testTheCookieIsKeptFromScriptsAndOtherSites() {
        let header = WebSharing.cookieHeader("abc")
        XCTAssertTrue(header.contains("HttpOnly"))
        XCTAssertTrue(header.contains("SameSite=Strict"))
        XCTAssertTrue(header.contains("\(WebSharing.cookieName)=abc"))
    }

    /// After the `#`, so that fetching the link — a message preview — sends
    /// the code to nobody.
    func testTheLinkCarriesItsCodeWhereItIsNotSent() {
        let offered = sharing.beginPairing()
        let link = sharing.pairingLink(host: "mac.local", pairing: offered)
        XCTAssertEqual(link, "http://mac.local:\(sharing.port)/pair#\(offered.secret)")
    }
}
