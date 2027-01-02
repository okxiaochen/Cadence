import Foundation
#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif

/// The devices that have been added, and the code that will add the next one.
///
/// On a Mac this lives in preferences and only the app touches it. On a server
/// two processes do — the one answering the page, and `cadence device` typed
/// into a shell, which is all the settings panel a machine without a screen
/// has. So there it is a file beside the database, changed under a lock and
/// read again before every answer: a device removed in the shell is out on its
/// next request, not after a restart.
struct DeviceLedger {
    struct Device: Codable, Identifiable, Equatable {
        var id: String
        var name: String
        var hash: String
        var added: Date
        var lastSeen: Date
        /// The hash of a code this device may hand to one other place — in
        /// practice its own Home Screen. See `WebSharing.handoff(for:)`.
        var handoff: String?
    }

    /// An AI that somebody has let use the tasks. See `AgentAccess`.
    struct Agent: Codable, Identifiable, Equatable {
        var id: String
        /// What it called itself.
        var name: String
        /// The hash of who it said it was when it was let in.
        var client: String
        var added: Date
        var lastSeen: Date
        var access: [Token]
        var refresh: [Token]
    }

    /// A widget on a phone, drawn by somebody else's app. See `WidgetAccess`.
    struct Widget: Codable, Identifiable, Equatable {
        var id: String
        var name: String
        /// The device it was set up from, and goes with.
        var device: String
        var hash: String
        var added: Date
        var lastSeen: Date
    }

    /// Where a device has said it takes notifications. See `PushAccess`.
    struct Subscription: Codable, Equatable {
        var device: String
        var endpoint: String
        /// What to seal them with, as its browser wrote it.
        var key: String
        var secret: String
        var added: Date
    }

    struct Push: Codable, Equatable {
        /// What the server signs with. Theirs are given out to this one.
        var key: String
        var subscriptions: [Subscription] = []
        /// What has been sent lately, so that starting again does not repeat it.
        var said: [String] = []
    }

    struct Token: Codable, Equatable {
        var hash: String
        var expires: Date?
    }

    struct Pairing: Codable, Equatable {
        /// What the link carries. Long, because nobody types it.
        var secret: String
        /// What is typed instead when there is no camera to point. Short, so
        /// it gets a handful of guesses and no more; absent from a link made
        /// to last longer than somebody would stand at the Mac reading digits.
        var digits: String?
        var expires: Date
        var misses = 0

        static func make(lasting seconds: TimeInterval) -> Pairing {
            Pairing(
                secret: DeviceLedger.randomToken(bytes: 24),
                digits: seconds <= 600 ? String(format: "%06d", Int.random(in: 0..<1_000_000)) : nil,
                expires: Date().addingTimeInterval(seconds)
            )
        }
    }

    struct Contents: Codable, Equatable {
        var devices: [Device] = []
        var pairing: Pairing?
        /// Where the world finds this server, when it is on the internet:
        /// `https://…`. Told to `cadence serve`, and kept here so that
        /// `cadence device add` prints a link that works.
        var address: String?
        /// Optional because a list written before there were any does not say,
        /// and one that cannot be read is taken for an empty one — which would
        /// put every device out.
        var agents: [Agent]?
        /// Optional for the same reason.
        var widgets: [Widget]?
        /// And for the same reason again.
        var push: Push?
    }

    let file: URL

    /// Beside the database it guards, so moving the folder moves both.
    init(besideDatabaseAt path: String) {
        file = URL(fileURLWithPath: path).deletingLastPathComponent().appendingPathComponent("devices.json")
    }

    func read() -> Contents {
        guard let data = try? Data(contentsOf: file) else { return Contents() }
        return (try? JSONDecoder().decode(Contents.self, from: data)) ?? Contents()
    }

    func write(_ contents: Contents) throws {
        let data = try JSONEncoder().encode(contents)
        // Written aside and moved into place, readable by its owner alone from
        // the first byte: a code that is waiting to be used is in here.
        let aside = file.deletingLastPathComponent().appendingPathComponent(".devices-\(UUID().uuidString)")
        guard FileManager.default.createFile(atPath: aside.path, contents: data, attributes: [.posixPermissions: 0o600]),
              rename(aside.path, file.path) == 0
        else {
            try? FileManager.default.removeItem(at: aside)
            throw CocoaError(.fileWriteUnknown)
        }
    }

    /// Runs `work` while no other process can be changing the list.
    func locked<T>(_ work: () throws -> T) rethrows -> T {
        let lock = open(file.path + ".lock", O_CREAT | O_RDWR, 0o600)
        defer { if lock >= 0 { flock(lock, LOCK_UN); close(lock) } }
        if lock >= 0 { flock(lock, LOCK_EX) }
        return try work()
    }

    func change<T>(_ work: (inout Contents) -> T) throws -> T {
        try locked {
            var contents = read()
            let before = contents
            let result = work(&contents)
            if contents != before { try write(contents) }
            return result
        }
    }

    // MARK: - Tokens

    /// `UInt8.random` draws from the system's own generator, which on every
    /// platform this runs on is the one meant for keys.
    static func randomToken(bytes count: Int) -> String {
        let bytes = (0..<count).map { _ in UInt8.random(in: .min ... .max) }
        return Data(bytes).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    static func hash(_ token: String) -> String {
        SHA256.hash(data: Data(token.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}
