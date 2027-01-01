import CoreImage.CIFilterBuiltins
import SwiftUI

struct SettingsView: View {
    /// Opens where it was left. Somebody adding a second device has come
    /// back for the panel they were in, not for the first one.
    @AppStorage("settingsTab") private var tab = "appearance"

    var body: some View {
        TabView(selection: $tab) {
            AppearanceSettings()
                .tabItem { Label("Appearance", systemImage: "paintbrush") }
                .tag("appearance")
            PlanningSettings()
                .tabItem { Label("Planning", systemImage: "clock") }
                .tag("planning")
            CalendarSettings()
                .tabItem { Label("Calendars", systemImage: "calendar") }
                .tag("calendars")
            NotificationSettings()
                .tabItem { Label("Alerts", systemImage: "bell") }
                .tag("alerts")
            StorageSettings()
                .tabItem { Label("Storage", systemImage: "externaldrive") }
                .tag("storage")
            DeviceSettings()
                .tabItem { Label("Devices", systemImage: "ipad.and.iphone") }
                .tag("devices")
            UpdateSettings()
                .tabItem { Label("Updates", systemImage: "arrow.down.circle") }
                .tag("updates")
        }
        .frame(width: 540, height: 460)
    }
}

private struct PlanningSettings: View {
    @Environment(AppModel.self) private var model
    @Environment(Preferences.self) private var preferences
    @AppStorage("showsMenuBarItem") private var showsMenuBarItem = true

    /// Held here rather than in the environment: there is nothing to keep in
    /// sync, because it holds no state of its own — it asks the system.
    @State private var launch = LaunchAtLogin()

    var body: some View {
        @Bindable var preferences = preferences

        Form {
            // One section, because the two are the same question asked twice:
            // whether Cadence is there when you are not looking at it. The
            // status item only exists while the app is running, so switching
            // it on and then not starting the app is a half-answer.
            Section("On this Mac") {
                Toggle("Open Cadence at login", isOn: Binding(
                    get: { launch.isOn },
                    set: { launch.set($0) }
                ))
                Toggle("Show the agenda in the menu bar", isOn: $showsMenuBarItem)

                if launch.needsApproval {
                    LabeledContent("Waiting") {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("macOS needs you to allow this under Login Items. "
                                 + "It asked once, in a notification.")
                            Button("Open Login Items") { launch.openLoginItemsSettings() }
                                .controlSize(.small)
                        }
                    }
                    .font(.caption)
                }

                if let failure = launch.failure {
                    Text(failure)
                        .font(.caption)
                        .foregroundStyle(.red)
                }

                // Worth saying before it is switched on rather than after it
                // quietly stops working: the login item points at this copy.
                if launch.isOn, let where_ = launch.unexpectedLocation {
                    Text("Started from \(where_) — the login item follows this "
                         + "copy, not the name. Move Cadence to Applications and "
                         + "switch this off and on again, or the morning it is "
                         + "deleted nothing will open and nothing will say why.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Section("Command line") {
                CommandLineToolRow()
            }

            Section("Scheduling") {
                Picker("Snap to", selection: $preferences.snapMinutes) {
                    ForEach([5, 10, 15, 30], id: \.self) { Text("\($0) min").tag($0) }
                }
                Picker("Default estimate", selection: $preferences.defaultEstimateMinutes) {
                    ForEach([15, 25, 30, 45, 60, 90], id: \.self) { Text(Format.duration($0)).tag($0) }
                }
            }

            Section("Timers") {
                Toggle(
                    "Time several tasks at once",
                    isOn: Binding(
                        get: { preferences.allowsConcurrentTimers },
                        set: { allows in
                            preferences.allowsConcurrentTimers = allows
                            // Switching to one-at-a-time with three clocks
                            // already going would leave a state the setting
                            // says is impossible.
                            if !allows { model.stopAllTimers() }
                        }
                    )
                )
                Text(preferences.allowsConcurrentTimers
                     ? "Starting a timer leaves any others running."
                     : "Starting a timer stops whatever else was running.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .onAppear { launch.refresh() }
    }

}

private struct CalendarSettings: View {
    @Environment(AppModel.self) private var model
    @Environment(SyncEngine.self) private var sync
    @Environment(Preferences.self) private var preferences

    var body: some View {
        Form {
            Section("Busy overlay") {
                switch model.eventKit.access {
                case .authorized:
                    if model.eventKit.sources.isEmpty {
                        Text("No calendars found.").foregroundStyle(.secondary)
                    } else {
                        ForEach(model.eventKit.sources) { source in
                            Toggle(isOn: Binding(
                                get: { !preferences.hiddenCalendarIDs.contains(source.id) },
                                set: { shown in
                                    if shown {
                                        preferences.hiddenCalendarIDs.remove(source.id)
                                    } else {
                                        preferences.hiddenCalendarIDs.insert(source.id)
                                    }
                                    model.refreshBusyEvents()
                                    sync.calendarChanged()
                                }
                            )) {
                                HStack(spacing: 6) {
                                    Dot(colorHex: source.colorHex)
                                    Text(source.title)
                                }
                            }
                        }
                    }
                case .denied:
                    Text("Calendar access is denied. Enable it in System Settings › Privacy & Security › Calendars.")
                        .foregroundStyle(.secondary)
                case .unknown:
                    Button("Connect Calendar") {
                        Task {
                            await model.eventKit.requestAccess()
                            model.refreshBusyEvents()
                        }
                    }
                }
            }

            // Only a Mac can read these calendars. A phone that opens the server
            // has what the Mac has told it and nothing else.
            if sync.server != nil {
                Section("On your other devices") {
                    Toggle("Show these calendars there too", isOn: Binding(
                        get: { sync.sharesCalendar }, set: { sync.sharesCalendar = $0 }
                    ))
                    .disabled(model.eventKit.access != .authorized)
                    Text("Sends the titles and times of events in the calendars switched on above to your server, "
                         + "from last month to four months ahead, and keeps them up to date while this Mac is on. "
                         + "Switched off, the server forgets them.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Section("Publish to Apple Calendar") {
                Toggle("Publish my blocks to a “Cadence” calendar", isOn: Binding(
                    get: { model.calendarSync.isEnabled },
                    set: { enabled in
                        model.calendarSync.isEnabled = enabled
                        if enabled { model.publishToCalendar() }
                    }
                ))
                .disabled(model.eventKit.access != .authorized)

                Text("Apple provides no way to make a calendar read-only. Cadence "
                     + "owns that calendar instead: your database is the source of "
                     + "truth, and anything you edit in Calendar.app is overwritten "
                     + "on the next sync.")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                if model.calendarSync.isEnabled {
                    Toggle("Also publish time I tracked", isOn: Binding(
                        get: { model.calendarSync.publishesTrackedTime },
                        set: { publishes in
                            model.calendarSync.publishesTrackedTime = publishes
                            // Turning it off sweeps the published sessions away
                            // on the same pass that stops matching them.
                            model.publishToCalendar()
                        }
                    ))

                    Text("Recorded sessions appear as “✓ Task name”, so the week in "
                         + "Calendar.app shows what happened beside what was planned. "
                         + "A running timer is not published until you stop it.")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    HStack {
                        Button("Sync Now") { model.publishToCalendar() }
                            .controlSize(.small)
                        if let synced = model.calendarSync.lastSyncedAt {
                            Text("last synced \(Format.time(synced))")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Remove Calendar", role: .destructive) {
                            try? model.calendarSync.removeManagedCalendar()
                            model.calendarSync.isEnabled = false
                        }
                        .controlSize(.small)
                    }
                }
            }

            RemindersSection()
        }
        .formStyle(.grouped)
        .onAppear { model.eventKit.loadSources() }
    }
}

private struct RemindersSection: View {
    @Environment(AppModel.self) private var model

    private var sync: RemindersSyncService { model.remindersSync }

    private static let privacy = URL(
        string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Reminders"
    )!

    var body: some View {
        Section("Apple Reminders") {
            Toggle("Keep open tasks in a “Cadence” list", isOn: Binding(
                get: { sync.isEnabled },
                set: { enabled in
                    guard enabled else {
                        sync.isEnabled = false
                        return
                    }
                    Task {
                        if sync.access == .unknown { await sync.requestAccess() }
                        guard sync.access == .authorized else { return }
                        sync.isEnabled = true
                        await model.syncReminders()
                    }
                }
            ))
            // Off is always allowed: refused access is no reason to be stuck on.
            .disabled(sync.access == .denied && !sync.isEnabled)

            if sync.access == .denied {
                HStack {
                    Text(sync.isEnabled
                         ? "Not syncing: macOS is not letting Cadence into Reminders."
                         : "macOS is not letting Cadence into Reminders.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Open System Settings…") {
                        NSWorkspace.shared.open(Self.privacy)
                    }
                    .controlSize(.small)
                }
            } else if sync.isEnabled, sync.access == .unknown {
                // Switched on, and macOS has no answer on record. Every pass
                // was being skipped without a word.
                HStack {
                    Text("Not syncing: macOS has yet to let Cadence into Reminders.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Allow Access…") { Task { await model.syncReminders() } }
                        .controlSize(.small)
                }
            } else {
                Text("Puts your tasks on your iPhone and Watch. Ticking one off there "
                     + "completes it here, and anything you add to the list becomes a "
                     + "new task in your Inbox — ⌘Z takes either back. Other changes "
                     + "made in Reminders are overwritten on the next sync.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if sync.isEnabled, sync.access == .authorized {
                HStack {
                    Button("Sync Now") { Task { await model.syncReminders() } }
                        .controlSize(.small)
                    if let synced = sync.lastSyncedAt {
                        Text("last synced \(Format.time(synced))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Remove List", role: .destructive) {
                        sync.isEnabled = false
                        try? sync.removeManagedList()
                    }
                    .controlSize(.small)
                }
            }
        }
        .onAppear { sync.refreshAuthorization() }
    }
}

// MARK: - AI

/// Choosing who the companion is, and editing one if none of them fit.
///
/// Under AI rather than Planning: the character is the voice of every reply the
/// assistant gives, and since the desktop window went it is the voice of
/// nothing else. It sat beside a “show on the desktop” toggle for as long as
/// that was the surface it spoke on.
///
/// Its own view rather than a `@ViewBuilder` on `AISettings` because it needs a
/// binding into the persona being edited, and a builder called from a body that
/// has already rebound `preferences` cannot have one.
private struct UpdateSettings: View {
    @Environment(Updater.self) private var updater

    @State private var backups: [URL] = []

    var body: some View {
        @Bindable var updater = updater

        Form {
            Section("Updates") {
                LabeledContent("Version", value: updater.currentVersion.description)
                Toggle("Check automatically", isOn: $updater.checksAutomatically)
                HStack {
                    Button("Check Now") { Task { await updater.checkNow() } }
                        .disabled(updater.state.isBusy)
                    if let checked = updater.lastCheckedAt {
                        Text("last checked \(Format.dateTime(checked))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            Section("Backups") {
                Text("A snapshot of your tasks is taken before every update, and "
                     + "the update is stopped if the snapshot cannot be read back.")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                if backups.isEmpty {
                    Text("No snapshots yet.").foregroundStyle(.secondary)
                } else {
                    ForEach(backups.prefix(5), id: \.self) { url in
                        HStack {
                            Text(url.deletingPathExtension().lastPathComponent)
                                .font(.caption.monospaced())
                                .lineLimit(1)
                            Spacer()
                            Text(size(of: url)).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }

                Button("Show in Finder") {
                    if let folder = try? DatabaseBackup.folder() {
                        NSWorkspace.shared.activateFileViewerSelecting([folder])
                    }
                }
                .controlSize(.small)
            }
        }
        .formStyle(.grouped)
        .onAppear { backups = (try? DatabaseBackup.list()) ?? [] }
    }

    private func size(of url: URL) -> String {
        let bytes = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        return ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
    }
}

// MARK: - Notifications


private struct NotificationSettings: View {
    @Environment(AppModel.self) private var model
    @Environment(NotificationService.self) private var notifications

    var body: some View {
        @Bindable var notifications = notifications

        Form {
            Section("Reminders") {
                switch notifications.authorization {
                case .authorized:
                    Toggle("Remind me when work starts", isOn: $notifications.isEnabled)

                    Picker("Warn me before", selection: $notifications.leadTimeMinutes) {
                        Text("Not at all").tag(0)
                        ForEach([2, 5, 10, 15, 30], id: \.self) { Text("\($0) min").tag($0) }
                    }
                    .disabled(!notifications.isEnabled)

                case .denied:
                    Text("Notifications are turned off for Cadence. Enable them in "
                         + "System Settings › Notifications.")
                        .foregroundStyle(.secondary)

                case .unknown:
                    Button("Turn On Notifications") {
                        Task {
                            await notifications.requestAuthorization()
                            await notifications.reschedule(from: model.agendaItems)
                        }
                    }
                }
            }

            Section {
                Text("A reminder carries Complete and Snooze actions, so a block "
                     + "can be dealt with without opening the app. Only scheduled "
                     + "work is announced — an all-day task has no moment to fire at.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .task { await notifications.refreshAuthorization() }
        .onChange(of: notifications.isEnabled) { _, _ in
            Task { await notifications.reschedule(from: model.agendaItems) }
        }
        .onChange(of: notifications.leadTimeMinutes) { _, _ in
            Task { await notifications.reschedule(from: model.agendaItems) }
        }
    }
}

// MARK: - Appearance

private struct AppearanceSettings: View {
    @Environment(Preferences.self) private var preferences

    var body: some View {
        @Bindable var preferences = preferences

        Form {
            Section("Appearance") {
                Picker("Theme", selection: $preferences.appAppearance) {
                    ForEach(AppAppearance.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
            }

            Section("Window background") {
                Picker("Style", selection: $preferences.backgroundStyle) {
                    ForEach(BackgroundStyle.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)

                if preferences.backgroundStyle != .solid {
                    VStack(alignment: .leading, spacing: Metrics.tight) {
                        Slider(value: $preferences.backgroundOpacity, in: 0...1) {
                            Text("Opacity")
                        } minimumValueLabel: {
                            Image(systemName: "circle.dotted")
                        } maximumValueLabel: {
                            Image(systemName: "circle.fill")
                        }

                        Text("Left is clear glass, right is nearly solid. "
                             + "The blur samples whatever is behind the window, "
                             + "so how it reads depends on your wallpaper.")
                            .font(Typography.rowMeta)
                            .foregroundStyle(.secondaryText)
                    }
                }
            }

            Section {
                Text("Translucency is decorative and costs a little performance. "
                     + "Solid is the most legible over a busy desktop.")
                    .font(Typography.rowMeta)
                    .foregroundStyle(.secondaryText)
            }
        }
        .formStyle(.grouped)
    }
}

/// Offers to put `cadence` on the PATH, and says plainly what it did.
///
/// Reads the file system every time it appears rather than keeping a flag:
/// the symlink is the record, and it can be removed by anything. See
/// `CommandLineTool` for why it is a symlink and not a copy.
private struct CommandLineToolRow: View {
    @State private var status = CommandLineTool.status
    @State private var failure: String?

    var body: some View {
        VStack(alignment: .leading, spacing: Metrics.regular) {
            switch status {
            case .installed:
                LabeledContent("Installed") {
                    HStack(spacing: Metrics.regular) {
                        Text(CommandLineTool.installPath)
                            .font(.system(.caption, design: .monospaced))
                            .textSelection(.enabled)
                        Button("Remove") { act(CommandLineTool.uninstall) }
                            .controlSize(.small)
                    }
                }

            case .notInstalled:
                LabeledContent("cadence") {
                    HStack(spacing: Metrics.regular) {
                        Button("Install") { act(CommandLineTool.install) }
                            .controlSize(.small)
                        Button("Copy Command") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(
                                CommandLineTool.manualCommand, forType: .string
                            )
                        }
                        .controlSize(.small)
                    }
                }

            case .foreign(let destination):
                LabeledContent("Already there") {
                    Text("Something else owns \(CommandLineTool.installPath) — "
                         + "it points at \(destination). Left alone.")
                }
                .font(.caption)

            case .missingFromBundle:
                LabeledContent("Unavailable") {
                    Text("This build does not contain the command line tool.")
                }
                .font(.caption)
            }

            Text("Lets your own AI, or a shell script, drive Cadence. "
                 + "`cadence schema` prints every command as JSON.")
                .font(.caption)
                .foregroundStyle(.secondary)

            if let failure {
                Text(failure)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .textSelection(.enabled)
            }
        }
        .onAppear { status = CommandLineTool.status }
        // Coming back from a terminal where it was just put there by hand.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            status = CommandLineTool.status
            if status == .installed { failure = nil }
        }
    }

    private func act(_ work: () throws -> Void) {
        failure = nil
        do {
            try work()
        } catch {
            // Both halves: what went wrong and the command that works anyway.
            // "Operation not permitted" on its own leaves somebody stuck.
            var message = error.localizedDescription
            if let recovery = (error as? LocalizedError)?.recoverySuggestion {
                message += "\n" + recovery
            }
            failure = message
        }
        status = CommandLineTool.status
    }
}

/// Whether this Mac is the only place the tasks are.
///
/// It is unless somebody says otherwise, and for most people it should be:
/// there is nothing here to set up, and nothing to run. The other choice is
/// for tasks that have to be reachable with this Mac shut.
private struct StorageSettings: View {
    @Environment(SyncEngine.self) private var sync
    @State private var wantsServer = false
    @State private var address = ""
    @State private var digits = ""
    @State private var problem: String?
    @State private var isJoining = false
    @State private var isLeaving = false

    var body: some View {
        Form {
            Section("Where your tasks are kept") {
                Picker("Keep them", selection: Binding(
                    get: { sync.server != nil || wantsServer },
                    set: { chooses in
                        problem = nil
                        if chooses { wantsServer = true } else if sync.server != nil { isLeaving = true } else { wantsServer = false }
                    }
                )) {
                    Text("On this Mac").tag(false)
                    Text("On a server, with a copy here").tag(true)
                }
                Text(sync.server != nil || wantsServer
                     ? "Your other devices open the server, so they work with this Mac shut. This Mac keeps "
                       + "everything as well: it works offline, and sends what changed when it is back."
                     : "Nothing to set up. Other devices can open Cadence while this Mac is on — see Devices.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if let server = sync.server {
                Section("Server") {
                    LabeledContent("Address") { Text(server).textSelection(.enabled) }
                    LabeledContent("Status") {
                        VStack(alignment: .trailing, spacing: Metrics.tight) {
                            StorageStatus(status: sync.status)
                            if sync.waiting > 0, sync.status != .syncing {
                                Text("\(sync.waiting) \(sync.waiting == 1 ? "change" : "changes") waiting to be sent")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    HStack {
                        Button("Sync Now") { sync.syncNow() }
                        Button("Stop Using This Server…") { isLeaving = true }
                    }
                    Text("Apple Calendar and Reminders are kept up by this Mac, so they wait while it is off.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } else if wantsServer {
                Section("Server") {
                    TextField("Address", text: $address, prompt: Text("https://….fly.dev"))
                    if !address.contains("#") {
                        TextField("Code", text: $digits, prompt: Text("000 000"))
                    }
                    if let problem {
                        Text(problem)
                            .font(.caption)
                            .foregroundStyle(.red)
                            .textSelection(.enabled)
                    }
                    Button(isJoining ? "Connecting…" : "Connect") { join() }
                        .disabled(isJoining || address.isEmpty)
                    Text("Run `cadence device add` on the server. Paste the link it prints, or type the server’s "
                         + "address and the six digits. Tasks already here and tasks already there are put together.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
        .confirmationDialog("Keep your tasks on this Mac only?", isPresented: $isLeaving) {
            Button("Stop Using This Server") {
                sync.leave()
                wantsServer = false
            }
        } message: {
            Text("Everything stays here, and what is on the server stays there. They stop hearing about each other.")
        }
    }

    private func join() {
        problem = nil
        isJoining = true
        Task {
            defer { isJoining = false }
            do {
                try await sync.join(address: address, digits: digits)
                (address, digits) = ("", "")
            } catch {
                problem = error.localizedDescription
            }
        }
    }
}

private struct StorageStatus: View {
    var status: SyncEngine.Status

    var body: some View {
        switch status {
        case .off: Text("Off")
        case .syncing: Text("Syncing…")
        case .upToDate(let when):
            Text("Up to date, as of \(when.formatted(date: .omitted, time: .shortened))")
        case .unreachable(let why):
            Text("Can’t reach it. Trying again by itself.").help(why)
        case .refused(let why):
            Text(why).foregroundStyle(.red)
        }
    }
}

/// Where else Cadence can be opened, and by what.
///
/// Off by default in the sense that matters: the page answers a browser on
/// this Mac and nothing else until the picker says otherwise. Nothing here
/// asks for a password, because nothing checks one — see `WebSharing`.
private struct DeviceSettings: View {
    @Environment(WebSharing.self) private var sharing
    @Environment(SyncEngine.self) private var sync
    @State private var host = ""

    var body: some View {
        @Bindable var sharing = sharing
        let addresses = sharing.addresses

        Form {
            // Where the tasks are on a server, that is what a phone should
            // open. This panel went on offering this Mac's own address after
            // the tasks had moved, which works at home and nowhere else.
            if sync.server != nil { ServerDevices() }

            Section(sync.server == nil ? "In a browser" : "Directly from this Mac") {
                Picker("Cadence can be opened", selection: $sharing.access) {
                    Text("On this Mac only").tag(WebSharing.Access.thisMac)
                    Text("On devices I add").tag(WebSharing.Access.network)
                }

                LabeledContent("On this Mac") {
                    Link("127.0.0.1:\(String(sharing.port))",
                         destination: URL(string: "http://127.0.0.1:\(sharing.port)")!)
                }

                if let problem = sharing.problem {
                    Text(problem)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .textSelection(.enabled)
                }

                Text(sync.server != nil
                     ? "Not needed with a server. A device added to this Mac opens Cadence only while the Mac is on "
                       + "and within reach."
                     : sharing.access == .network
                     ? "Anything on a network this Mac is on can reach the page that asks for a code; "
                       + "only a device added below gets past it. The connection is not encrypted — "
                       + "on Wi-Fi you would not trust, come in over Tailscale or a VPN."
                     : "The same window, in a browser. Nothing off this Mac can reach it.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if sharing.access == .network, sync.server == nil || !sharing.devices.isEmpty {
                Section(sync.server == nil ? "Devices" : "Added to this Mac") {
                    if sharing.devices.isEmpty, sharing.pairing == nil {
                        Text("None yet. A device is added once and remembered — there is no password to keep.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    ForEach(sharing.devices) { device in
                        LabeledContent {
                            Button("Remove") { sharing.remove(device) }
                                .controlSize(.small)
                        } label: {
                            Text(device.name)
                            Text("Added \(device.added.formatted(date: .abbreviated, time: .omitted)) · "
                                 + "last here \(device.lastSeen.formatted(.relative(presentation: .named)))")
                        }
                    }

                    if let pairing = sharing.pairing {
                        PairingCard(
                            pairing: pairing,
                            link: sharing.pairingLink(host: chosen(from: addresses), pairing: pairing),
                            open: "\(chosen(from: addresses)):\(String(sharing.port))"
                        )
                        if addresses.count > 1 {
                            Picker("Reach this Mac at", selection: Binding(
                                get: { chosen(from: addresses) }, set: { host = $0 }
                            )) {
                                ForEach(addresses) { Text("\($0.host) — \($0.label)").tag($0.host) }
                            }
                        }
                        Button("Cancel") { sharing.cancelPairing() }
                            .controlSize(.small)
                    } else if sync.server != nil {
                        // They are listed so that they can be removed.
                        EmptyView()
                    } else if addresses.isEmpty {
                        Text("This Mac is not on a network.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        Button("Add a Device…") { sharing.beginPairing() }
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    private func chosen(from addresses: [WebSharing.Address]) -> String {
        addresses.contains { $0.host == host } ? host : (addresses.first?.host ?? "")
    }
}

/// Who may open the server, and a way to let in one more.
private struct ServerDevices: View {
    @Environment(SyncEngine.self) private var sync
    @State private var listing: WebSharing.Listing?
    @State private var offer: (pairing: WebSharing.Pairing, link: String, open: String)?
    @State private var problem: String?
    @State private var isAsking = false
    @State private var copied = false

    var body: some View {
        Section("Devices") {
            if let listing {
                ForEach(listing.devices) { device in
                    LabeledContent {
                        if device.id == listing.you {
                            Text("This Mac").foregroundStyle(.secondary)
                        } else {
                            Button("Remove") { ask { try await sync.removeDevice(device.id) } }
                                .controlSize(.small)
                        }
                    } label: {
                        Text(device.name)
                        Text("Added \(device.added.formatted(date: .abbreviated, time: .omitted)) · "
                             + "last here \(device.lastSeen.formatted(.relative(presentation: .named)))")
                    }
                }
            }
            if let offer {
                PairingCard(pairing: offer.pairing, link: offer.link, open: offer.open)
                Button("Cancel") {
                    self.offer = nil
                    ask { try await sync.cancelOffer() }
                }
                .controlSize(.small)
            } else {
                Button(isAsking ? "Asking the Server…" : "Add a Device…") {
                    isAsking = true
                    ask { offer = try await sync.offerDevice() }
                }
                .disabled(isAsking || listing == nil)
            }
            if let problem {
                Text(problem)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .textSelection(.enabled)
            }
            Text("They open the server, from anywhere, whether or not this Mac is on. A device is added once "
                 + "and remembered — there is no password to keep.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        // Asked again while the panel is open, so that a phone appears here
        // when it has been added and the code it used goes.
        .task {
            while !Task.isCancelled {
                await refresh()
                try? await Task.sleep(for: .seconds(offer == nil ? 10 : 2))
            }
        }
        if let listing, let place = listing.widgetPage { widgets(listing.widgets ?? [], at: place) }
        if let listing, let place = listing.mcp { agents(listing.agents ?? [], at: place) }
    }

    /// Set up on the phone, where the app that draws it is.
    @ViewBuilder
    private func widgets(_ widgets: [WebSharing.Listing.Entry], at place: String) -> some View {
        Section("Widget") {
            LabeledContent("Open on the phone") {
                Text(place)
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
            }
            ForEach(widgets) { widget in
                LabeledContent {
                    Button("Remove") { ask { try await sync.removeDevice(widget.id) } }
                        .controlSize(.small)
                } label: {
                    Text(widget.name)
                    Text("Added \(widget.added.formatted(date: .abbreviated, time: .omitted)) · "
                         + "last here \(widget.lastSeen.formatted(.relative(presentation: .named)))")
                }
            }
            Text("Today or the next seven days on the Home Screen of an iPhone or iPad, and on its Lock Screen. It is drawn by "
                 + "Scripting, an app from the App Store. All it can do is read those two lists and tick what is on "
                 + "them, and it goes when the device it was set up from is removed.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    /// Claude and the like, which come from their own maker's machines and so
    /// need an address rather than a code.
    @ViewBuilder
    private func agents(_ agents: [WebSharing.Listing.Entry], at place: String) -> some View {
        Section("AI, over MCP") {
            LabeledContent("Server URL") {
                HStack(spacing: Metrics.regular) {
                    Text(place)
                        .font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled)
                    Button(copied ? "Copied" : "Copy") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(place, forType: .string)
                        copied = true
                        Task {
                            try? await Task.sleep(for: .seconds(2))
                            copied = false
                        }
                    }
                    .controlSize(.small)
                }
            }
            ForEach(agents) { agent in
                LabeledContent {
                    Button("Remove") { ask { try await sync.removeDevice(agent.id) } }
                        .controlSize(.small)
                } label: {
                    Text(agent.name)
                    Text("Allowed \(agent.added.formatted(date: .abbreviated, time: .omitted)) · "
                         + "last here \(agent.lastSeen.formatted(.relative(presentation: .named)))")
                }
            }
            Text("Give this to Claude, or another AI that takes remote MCP servers, as a custom connector. It sends you to a "
                 + "page that asks whether to allow it; press Allow on a device that is in the list above. It can then "
                 + "read, add and change tasks, and see when you are busy but not with what. It cannot delete a task "
                 + "for good. What it reads goes to whoever makes it.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func refresh() async {
        do {
            let latest = try await sync.devices()
            guard !Task.isCancelled else { return }
            // Used, or run out. Not merely not there yet: the offer is only
            // set once the server has it.
            if !latest.isOffering, !isAsking { offer = nil }
            listing = latest
            problem = nil
        } catch {
            if !Task.isCancelled { problem = error.localizedDescription }
        }
    }

    private func ask(_ work: @escaping () async throws -> Void) {
        Task {
            var failure: String?
            do { try await work() } catch { failure = error.localizedDescription }
            isAsking = false
            await refresh()
            if let failure { problem = failure }
        }
    }
}

/// The code, both ways of presenting it, and how long it has.
private struct PairingCard: View {
    var pairing: WebSharing.Pairing
    var link: String
    var open: String

    var body: some View {
        HStack(alignment: .top, spacing: Metrics.comfortable) {
            if let image = Self.code(for: link) {
                Image(nsImage: image)
                    .interpolation(.none)
                    .resizable()
                    .frame(width: 124, height: 124)
                    // A camera finds the code by the white around it, and
                    // in a dark window there is none unless it is put there.
                    .padding(6)
                    .background(.white, in: RoundedRectangle(cornerRadius: 6))
                    .accessibilityLabel("A code for the device's camera")
            }
            VStack(alignment: .leading, spacing: Metrics.regular) {
                Text("Point the device's camera at this.")
                if let digits = pairing.digits {
                    Text("Or open \(open) on it and type")
                        .foregroundStyle(.secondary)
                    Text(digits.prefix(3) + " " + digits.suffix(3))
                        .font(.system(.title2, design: .monospaced).weight(.semibold))
                        .textSelection(.enabled)
                }
                Text("Good until \(pairing.expires.formatted(date: .omitted, time: .shortened)), for one device.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private static func code(for text: String) -> NSImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        let representation = NSCIImageRep(ciImage: output)
        let image = NSImage(size: representation.size)
        image.addRepresentation(representation)
        return image
    }
}
