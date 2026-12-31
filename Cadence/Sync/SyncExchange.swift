import Foundation
import GRDB

/// One round between a Mac and the server it keeps its tasks on: here is what
/// changed at my end, and what has at yours?
///
/// The same request does both, so a round either happened or did not. Sent
/// twice — the answer was lost, the lid was closed — it does nothing the
/// second time, because a change that is already there does not beat itself.
enum SyncExchange {
    /// Raised when the two ends could no longer understand each other.
    static let version = 1

    struct Request: Codable {
        var version = SyncExchange.version
        /// The server this copy believes it is talking to.
        var peerID: String?
        var since: Int64
        var changes: [SyncChange]
        var person: Person?
    }

    struct Response: Codable {
        var version = SyncExchange.version
        var copyID: String
        /// Where to ask from next time.
        var seq: Int64
        /// This is not the server you were talking to, or not as you left it.
        /// Nothing was exchanged: start again, from nothing, with everything.
        var startOver = false
        var changes: [SyncChange]
    }

    /// What a server cannot know about the person whose tasks it keeps, and
    /// their Mac can: "tomorrow at two" is a different moment in Berlin.
    struct Person: Codable, Equatable {
        var timeZone: String
        var locale: String
        var accent: String?
    }

    // MARK: - The server's side

    static func answer(_ request: Request, in writer: any DatabaseWriter) throws -> Response {
        try writer.write { db in
            let copyID = try SyncLog.copyID(db)
            let seq = try SyncLog.seq(db)
            if (request.peerID ?? copyID) != copyID || request.since > seq || (request.peerID == nil && request.since > 0) {
                return Response(copyID: copyID, seq: seq, startOver: true, changes: [])
            }

            let taken = try SyncMerge.apply(db, request.changes, relaying: true)
            let sent = Dictionary(request.changes.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })

            var changes = try SyncLog.changes(db, since: request.since)
            // What came in is not news to whoever sent it — unless putting
            // things right afterwards changed it again.
            changes.removeAll { sent[$0.id]?.changedAt == $0.changedAt && taken.contains($0.id) }
            // What was turned down is: something here is newer.
            let included = Set(changes.map(\.id))
            for (id, change) in sent where !taken.contains(id) && !included.contains(id) {
                if let mine = try SyncLog.current(db, table: change.table, key: change.key), mine != change {
                    changes.append(mine)
                }
            }
            return Response(copyID: copyID, seq: try SyncLog.seq(db), changes: changes)
        }
    }

    // MARK: - The Mac's side

    /// What to send, and our own count as of then.
    static func compose(in writer: any DatabaseWriter, person: Person?) throws -> (Request, upTo: Int64) {
        try writer.read { db in
            let place = try SyncLog.place(db)
            let request = Request(
                peerID: place.peerID, since: place.pulled,
                changes: try SyncLog.changes(db, since: place.pushed), person: person
            )
            return (request, try SyncLog.seq(db))
        }
    }

    /// Takes the answer in. False when there is another round to do.
    static func settle(_ response: Response, upTo: Int64, in writer: any DatabaseWriter) throws -> Bool {
        try writer.write { db in
            if response.startOver {
                try SyncLog.offerEverything(db)
                try SyncLog.setPlace(db, .init(peerID: nil, pulled: 0, pushed: 0))
                return false
            }
            try SyncMerge.apply(db, response.changes, relaying: false)
            try SyncLog.setPlace(db, .init(peerID: response.copyID, pulled: response.seq, pushed: upTo))
            return try SyncLog.seq(db) == upTo
        }
    }

    /// How many rows are waiting to be sent.
    static func waiting(_ db: Database) throws -> Int {
        try Int.fetchOne(db, sql: """
            SELECT COUNT(*) FROM sync_row WHERE seq > (SELECT pushed FROM sync_state)
            """) ?? 0
    }

    /// Stops following a server. What is here stays, and is all of it.
    static func leave(_ db: Database) throws {
        try SyncLog.offerEverything(db)
        try SyncLog.setPlace(db, .init(peerID: nil, pulled: 0, pushed: 0))
    }
}
