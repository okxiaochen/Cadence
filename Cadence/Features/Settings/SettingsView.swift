import SwiftUI

struct SettingsView: View {
    var body: some View {
        TabView {
            AppearanceSettings()
                .tabItem { Label("Appearance", systemImage: "paintbrush") }
            PlanningSettings()
                .tabItem { Label("Planning", systemImage: "clock") }
            CalendarSettings()
                .tabItem { Label("Calendars", systemImage: "calendar") }
            NotificationSettings()
                .tabItem { Label("Alerts", systemImage: "bell") }
            UpdateSettings()
                .tabItem { Label("Updates", systemImage: "arrow.down.circle") }
        }
        .frame(width: 540, height: 420)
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
            .disabled(sync.access == .denied)

            if sync.access == .denied {
                Text("Reminders access is denied. Enable it in System Settings › Privacy & Security › Reminders.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Text("Puts your tasks on your iPhone and Watch. Ticking one off there "
                     + "completes it here, and anything you add to the list becomes a "
                     + "new task in your Inbox — ⌘Z takes either back. Other changes "
                     + "made in Reminders are overwritten on the next sync.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if sync.isEnabled {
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
