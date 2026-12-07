import AppKit
import Foundation
import Observation
import ServiceManagement

/// Whether macOS opens Cadence when you log in.
///
/// Deliberately **not** backed by `Preferences`. The login item is the system's
/// record, not ours, and it can be switched off in System Settings › General ›
/// Login Items without the app being told. A mirrored `UserDefaults` flag would
/// go on claiming the thing was on long after it had stopped happening, which
/// is worse than not offering the switch — somebody would notice Cadence was
/// not there in the morning and have nowhere to look. `SMAppService.mainApp` is
/// asked every time instead, and the status it gives back *is* the state.
@MainActor
@Observable
final class LaunchAtLogin {

    private(set) var status: SMAppService.Status
    /// The last failure, in words somebody can act on. Cleared by the next
    /// attempt that works.
    private(set) var failure: String?

    /// `nonisolated(unsafe)` so `deinit` can hand it back. Written once in
    /// `init` and read once in `deinit`, and nothing else ever touches it, so
    /// there is no concurrent access for the isolation to be protecting.
    /// Letting it leak instead would accumulate an observer every time the
    /// Settings window is opened.
    private nonisolated(unsafe) var activationObserver: (any NSObjectProtocol)?

    init() {
        status = SMAppService.mainApp.status
        // The one change we can never be notified of: switching the item off in
        // System Settings tells us nothing. Coming back to the app is the
        // moment it would have happened, so that is when to look again.
        activationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
    }

    deinit {
        if let activationObserver {
            NotificationCenter.default.removeObserver(activationObserver)
        }
    }

    func refresh() {
        status = SMAppService.mainApp.status
    }

    /// Registered, whether or not the system has finished agreeing to it.
    ///
    /// `.requiresApproval` reads as on because it *is* on as far as the user's
    /// intent goes — they asked, and what is left is a confirmation they give
    /// elsewhere. Showing the switch snapping back off would read as the app
    /// refusing, and they would try again rather than go and approve it.
    var isOn: Bool { status == .enabled || status == .requiresApproval }

    /// Switched on here but still waiting to be allowed in System Settings.
    /// macOS posts its own notification about this once; by the time anybody
    /// opens this panel that notification is usually long gone.
    var needsApproval: Bool { status == .requiresApproval }

    func set(_ on: Bool) {
        do {
            // Guarded rather than called blind: registering something already
            // registered throws, and the thrown error says "Operation not
            // permitted", which reads like a refusal rather than a no-op.
            if on {
                guard !isOn else { return }
                try SMAppService.mainApp.register()
            } else {
                guard isOn else { return }
                try SMAppService.mainApp.unregister()
            }
            failure = nil
        } catch {
            failure = error.localizedDescription
        }
        refresh()
    }

    func openLoginItemsSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }

    /// Where macOS would start Cadence from, when that is somewhere surprising.
    ///
    /// The login item records *this copy's path*, not "the app called Cadence".
    /// Switching it on from a build running out of DerivedData, or from a copy
    /// still sitting in Downloads, registers that path — and it keeps working
    /// until the day that copy is deleted, at which point nothing opens and
    /// there is no error anywhere to explain why.
    var unexpectedLocation: String? {
        let path = Bundle.main.bundleURL.deletingLastPathComponent().path
        let expected = ["/Applications", "\(NSHomeDirectory())/Applications"]
        return expected.contains(path) ? nil : path
    }
}
