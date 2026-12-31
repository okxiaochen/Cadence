import Foundation
import GRDB

/// The server's end of keeping copies the same: answering them, and knowing
/// when there is something to tell the ones that are waiting to hear.
@MainActor
final class SyncHub {
    private let database: AppDatabase
    private var watching: AnyDatabaseCancellable?
    private(set) var seq: Int64 = 0

    var onChange: (() -> Void)?

    init(model: AppModel) {
        database = model.database
        model.onExternalChange.append { [weak self] in self?.watch() }
        watch()
    }

    private func watch() {
        watching = ValueObservation.tracking(SyncLog.seq).start(
            in: database.writer,
            onError: { _ in },
            onChange: { [weak self] seq in
                MainActor.assumeIsolated {
                    guard let self, self.seq != seq else { return }
                    self.seq = seq
                    self.onChange?()
                }
            }
        )
    }

    struct Refusal: LocalizedError { var errorDescription: String? }

    func answer(_ body: Data) throws -> Data {
        struct Hello: Decodable { var version: Int }
        guard let hello = try? JSONDecoder().decode(Hello.self, from: body) else {
            throw Refusal(errorDescription: "That was not something to sync.")
        }
        guard hello.version == SyncExchange.version else {
            throw Refusal(errorDescription: hello.version > SyncExchange.version
                ? "This server runs an older Cadence than your Mac. Update the server."
                : "This Mac runs an older Cadence than your server. Update Cadence.")
        }
        let request = try JSONDecoder().decode(SyncExchange.Request.self, from: body)
        let response = try SyncExchange.answer(request, in: database.writer)
        #if !canImport(AppKit)
        if let person = request.person { ServerPerson.learn(person) }
        #endif
        return try JSONEncoder().encode(response)
    }
}
