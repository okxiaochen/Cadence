import XCTest
@testable import Cadence

/// The list of devices as a server keeps it: a file that two programs write.
@MainActor
final class DeviceLedgerTests: XCTestCase {

    private var folder: URL!
    private var ledger: DeviceLedger!
    private var sharing: WebSharing!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("ledger-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        ledger = DeviceLedger(besideDatabaseAt: folder.appendingPathComponent("cadence.sqlite").path)
        // Port 0 is any port that is free: nothing here goes over a socket.
        sharing = WebSharing(
            model: AppModel(database: try .inMemory()), preferences: .shared, ledger: ledger,
            port: 0, listensBeyondLoopback: false
        )
    }

    override func tearDown() async throws {
        sharing = nil
        try? FileManager.default.removeItem(at: folder)
    }

    private func offer(lasting seconds: TimeInterval = 600) throws -> DeviceLedger.Pairing {
        let pairing = DeviceLedger.Pairing.make(lasting: seconds)
        try ledger.change { $0.pairing = pairing }
        return pairing
    }

    private func token(_ redemption: WebSharing.Redemption) -> String? {
        if case .paired(let token) = redemption { return token }
        return nil
    }

    func testACodeMadeInAShellLetsADeviceIntoTheRunningServer() async throws {
        let pairing = try offer()
        let token = try XCTUnwrap(token(sharing.redeem(code: pairing.digits!, deviceName: "iPad")))
        XCTAssertEqual(sharing.device(holding: token)?.name, "iPad")
        XCTAssertEqual(ledger.read().devices.map(\.name), ["iPad"])
        XCTAssertNil(ledger.read().pairing, "the code was left for somebody else")
        XCTAssertNil(self.token(sharing.redeem(code: pairing.secret, deviceName: "Another")))
    }

    func testADeviceRemovedInAShellIsOutOnItsNextRequest() async throws {
        let token = try XCTUnwrap(token(sharing.redeem(code: try offer().secret, deviceName: "iPad")))
        XCTAssertNotNil(sharing.device(holding: token))
        try ledger.change { $0.devices = [] }
        XCTAssertNil(sharing.device(holding: token))
    }

    /// The server notes when a device was last here. Doing that must not put
    /// back one the shell has just removed, nor lose a code it has just made.
    func testNotingAVisitDoesNotUndoWhatTheShellDid() async throws {
        let token = try XCTUnwrap(token(sharing.redeem(code: try offer().secret, deviceName: "iPad")))
        let device = try XCTUnwrap(sharing.device(holding: token))
        let waiting = try offer()
        try ledger.change { $0.devices = [] }
        sharing.sawDevice(device)
        XCTAssertEqual(ledger.read().devices, [])
        XCTAssertEqual(ledger.read().pairing?.secret, waiting.secret)
    }

    func testWrongGuessesAreCountedAcrossTheFile() async throws {
        let pairing = try offer()
        let wrong = pairing.digits == "000000" ? "111111" : "000000"
        for _ in 0..<5 { XCTAssertNil(token(sharing.redeem(code: wrong, deviceName: "?"))) }
        XCTAssertNil(ledger.read().pairing?.digits, "a sixth guess was still possible")
        XCTAssertNil(token(sharing.redeem(code: pairing.digits!, deviceName: "?")))
    }

    /// On the internet anybody can use up the guesses. That must not be a way
    /// of keeping the owner's own iPad out.
    func testAStrangersGuessesDoNotSpoilTheLink() async throws {
        let pairing = try offer()
        for guess in 0..<40 { _ = sharing.redeem(code: "x\(guess)", deviceName: "?") }
        XCTAssertNotNil(token(sharing.redeem(code: pairing.secret, deviceName: "iPad")))
    }

    // MARK: Each device's own view

    private func device(_ name: String) throws -> DeviceLedger.Device {
        let token = try XCTUnwrap(token(sharing.redeem(code: try offer().secret, deviceName: name)))
        return try XCTUnwrap(sharing.device(holding: token))
    }

    /// A phone going to another list must not turn the page on an iPad.
    func testEachDeviceLooksAtItsOwnList() async throws {
        let phone = sharing.bridge(for: try device("iPhone")), pad = sharing.bridge(for: try device("iPad"))
        _ = try phone.perform("setSelection", ["key": "smart.anytime"])
        XCTAssertEqual(phone.model.query.selection.storageKey, "smart.anytime")
        XCTAssertNotEqual(pad.model.query.selection.storageKey, "smart.anytime")
        XCTAssertTrue(phone.isOneDevices)
    }

    func testWhatOneDeviceWritesTheOtherHasAndOnlyItsWriterUndoes() async throws {
        let phone = sharing.bridge(for: try device("iPhone")), pad = sharing.bridge(for: try device("iPad"))
        _ = try phone.perform("createTask", ["text": "Filed on the phone today"])
        try await until("the iPad has it") { pad.model.rows.contains { $0.todo.title == "Filed on the phone" } }
        _ = try? pad.perform("undo", [:])
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertTrue(pad.model.rows.contains { $0.todo.title == "Filed on the phone" }, "the iPad undid what the phone did")
        _ = try phone.perform("undo", [:])
        try await until("undone on both") { !pad.model.rows.contains { $0.todo.title == "Filed on the phone" } }
    }

    /// They are let go when there are many, and really go: each one watches
    /// the database for as long as it is there.
    func testAViewLongUnusedIsLetGo() async throws {
        let first = try device("First")
        weak var bridge = sharing.bridge(for: first)
        weak var model = bridge?.model
        XCTAssertNotNil(model)
        for index in 0..<8 { _ = sharing.bridge(for: try device("Device \(index)")) }
        try await until("the first one's view is gone") { bridge == nil && model == nil }
        // And a page that was on it is behind the one that takes its place.
        XCTAssertGreaterThan(sharing.bridge(for: first).version, 1_000_000)
    }

    private func until(_ what: String, _ test: () -> Bool) async throws {
        for _ in 0..<200 {
            if test() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("never happened: \(what)")
    }

    func testAskingWithoutACodeWritesNothing() async throws {
        try ledger.change { $0.address = "https://tasks.example.com" }
        let before = try FileManager.default.attributesOfItem(atPath: ledger.file.path)[.systemFileNumber] as? Int
        for _ in 0..<5 { _ = sharing.redeem(code: "123456", deviceName: "?") }
        let after = try FileManager.default.attributesOfItem(atPath: ledger.file.path)[.systemFileNumber] as? Int
        XCTAssertEqual(before, after, "the file was written again")
        _ = sharing.redeem(code: try offer().secret, deviceName: "iPad")
        XCTAssertEqual(ledger.read().address, "https://tasks.example.com", "adding a device lost the address")
    }

    func testTheFileIsItsOwnersAloneAndHoldsNoCookie() async throws {
        let token = try XCTUnwrap(token(sharing.redeem(code: try offer().secret, deviceName: "iPad")))
        let attributes = try FileManager.default.attributesOfItem(atPath: ledger.file.path)
        XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o600)
        XCTAssertFalse(try String(contentsOf: ledger.file, encoding: .utf8).contains(token))
    }
}

#if os(macOS)
/// What somebody types into Settings › Storage.
@MainActor
final class ServerAddressTests: XCTestCase {
    private func read(_ address: String, _ digits: String = "") throws -> [String] {
        let (server, code) = try SyncEngine.read(address: address, digits: digits)
        return [server, code]
    }

    func testALinkCarriesItsOwnCode() async throws {
        XCTAssertEqual(try read(" http://cadence:8790/pair#abc-DEF_1 \n"), ["http://cadence:8790", "abc-DEF_1"])
    }

    func testAnAddressIsFilledInAroundWhatWasTyped() async throws {
        XCTAssertEqual(try read("cadence", "333 101"), ["http://cadence:8790", "333101"])
        XCTAssertEqual(try read("100.64.0.7:9000/", "333101"), ["http://100.64.0.7:9000", "333101"])
        XCTAssertEqual(try read("https://cadence.example.ts.net", "333101"), ["https://cadence.example.ts.net", "333101"])
        XCTAssertEqual(try read("http://[fd7a::1]:8790", "333101"), ["http://[fd7a::1]:8790", "333101"])
    }

    func testWhatCannotWorkIsSaidBeforeItIsTried() async throws {
        XCTAssertThrowsError(try read("cadence"), "no code")
        XCTAssertThrowsError(try read("", "333101"))
        XCTAssertThrowsError(try read("ftp://cadence", "333101"))
    }
}
#endif
