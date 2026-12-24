import SwiftUI

@main
struct CadenceApp: App {
    @State private var model: AppModel
    @State private var quickCapture: QuickCaptureController
    @State private var preferences = Preferences.shared
    @State private var updater: Updater
    @State private var notifications: NotificationService
    @State private var sharing: WebSharing
    @State private var startupError: String?

    /// The View menu drives whichever interface is on screen, and the two keep
    /// their layout under different keys so trying one leaves the other as it
    /// was.
    @AppStorage(WebInterface.isOn ? WebInterface.Key.layout : "workspaceMode")
    private var mode: WorkspaceMode = WebInterface.isOn ? .split : .list
    @AppStorage(WebInterface.isOn ? WebInterface.Key.showsSidebar : SidebarVisibility.key)
    private var showsSidebar = true

    /// `@AppStorage` rather than a Binding built from Preferences: a computed
    /// property hands `MenuBarExtra` a freshly constructed Binding on every
    /// Scene evaluation, which SwiftUI reads as a change and re-evaluates, and
    /// the app spins at 100% CPU. This projected binding is stable.
    @AppStorage("showsMenuBarItem") private var showsMenuBarItem = true

    /// Available in `App` scope, which is what lets a menu command open a
    /// window without routing through a view.
    @Environment(\.openWindow) private var openWindow

    private func openReportWindow() {
        NSApp.activate(ignoringOtherApps: true)
        openWindow(id: "report")
    }

    init() {
        // Overlay scrollers rather than the legacy kind with a slot.
        //
        // `NSScroller` draws that slot itself, opaque and near-white, so no
        // amount of hiding a scroll view's background reaches it — and over a
        // window you can see through it reads as a bright bar laid on the blur.
        // Which style you get otherwise depends on the input device: a trackpad
        // gets overlay, a mouse gets legacy.
        //
        // Setting `scrollerStyle` on each `NSScrollView` was tried first and
        // does not hold. The property reads back as overlay and the layout
        // stays legacy, because SwiftUI reassigns it from the system preference
        // afterwards. This changes what the system preference *is* for this
        // process, so there is nothing to be reassigned from.
        //
        // Registered rather than set: the registration domain sits below the
        // user's own, so somebody who has explicitly asked for scrollbars that
        // are always visible still gets them. Ours is only the default.
        UserDefaults.standard.register(defaults: ["AppleShowScrollBars": "WhenScrolling"])

        let database: AppDatabase
        var failure: String?
        do {
            database = try AppDatabase.onDisk()
            if database.repairedOrphanRows > 0 {
                // Quiet repairs are how a database ends up mysteriously
                // different. Say it once, plainly.
                failure = "Repaired \(database.repairedOrphanRows) leftover "
                    + "\(database.repairedOrphanRows == 1 ? "row" : "rows") from a task "
                    + "that had been deleted outside Cadence. Your tasks are unaffected."
            }
        } catch {
            // Never lose the session to a bad file: run in memory and say so.
            failure = "Could not open the database (\(error.localizedDescription)). "
                + "Running in memory — changes will not be saved."
            database = try! AppDatabase.inMemory()
        }

        let model = AppModel(database: database)
        _model = State(initialValue: model)
        _quickCapture = State(initialValue: QuickCaptureController(model: model))
        _updater = State(initialValue: Updater(database: database))
        _notifications = State(initialValue: NotificationService(model: model))
        _sharing = State(initialValue: WebSharing(model: model, preferences: Preferences.shared))
        _startupError = State(initialValue: failure)
    }

    var body: some Scene {
        Window("Cadence", id: "main") {
            Group {
                if WebInterface.isOn { WebRootView() } else { RootView() }
            }
                .environment(model)
                .environment(preferences)
                .environment(updater)
                .environment(notifications)
                .environment(sharing)
                .task {
                    preferences.appAppearance.apply()
                    if let startupError { model.errorMessage = startupError }
                    await notifications.refreshAuthorization()
                    await updater.checkInBackground()
                    GlobalHotkey.shared.register(.quickCapture) { [quickCapture] in
                        Task { @MainActor in quickCapture.toggle() }
                    }
                    // ⌥⇧Space: start or stop the clock without leaving
                    // whatever you are actually working in.
                    GlobalHotkey.shared.register(
                        .toggleTimer,
                        modifiers: GlobalHotkey.Modifiers.optionShift
                    ) { [model] in
                        Task { @MainActor in model.toggleTimerForFocusedTask() }
                    }
                }
                // `cadence://…` from a script, a launcher or a git hook.
                .onOpenURL { url in
                    URLCommandHandler.handle(url, model: model) { openWindow(id: $0) }
                }
        }
        .defaultSize(width: 1200, height: 760)
        .commands { commands }
        // The page's detail panel is inside this window. Asked for from the
        // menu bar or a notification with the window closed or in the Dock,
        // there would be nothing to see — so the window comes with it.
        .onChange(of: model.inspectRequests) { _, _ in
            guard WebInterface.isOn, model.inspectedID != nil else { return }
            let main = NSApp.windows.first { ($0.identifier?.rawValue ?? "").hasPrefix("main") }
            if let main, main.isMiniaturized { main.deminiaturize(nil) }
            if main?.isVisible != true { openWindow(id: "main") }
        }

        // Its own window rather than a fourth workspace mode: this is something
        // you open on a Friday and close again, not a way of working.
        Window("Time Report", id: "report") {
            TimeReportView()
                .environment(model)
                .environment(preferences)
        }
        .defaultSize(width: 520, height: 620)

        MenuBarExtra(isInserted: $showsMenuBarItem) {
            MenuBarView()
                .environment(model)
                .environment(preferences)
        } label: {
            // Icon plus a count, not the next task's title: a label whose width
            // changes every few minutes shoves every other status item sideways.
            // Two digits is a bounded, and therefore tolerable, amount of drift.
            Image(systemName: model.menuBarSymbol)
            Text(model.menuBarLabel(includingOverdue: preferences.showsOverdue))
        }
        .menuBarExtraStyle(.window)

        Settings {
            SettingsView()
                .environment(model)
                .environment(preferences)
                .environment(updater)
                .environment(notifications)
                .environment(sharing)
        }
    }

    @CommandsBuilder
    private var commands: some Commands {
        CommandGroup(after: .newItem) {
            Button("New Task") {
                NSApp.activate(ignoringOtherApps: true)
                NotificationCenter.default.post(name: .focusComposer, object: nil)
            }
            .keyboardShortcut("n", modifiers: .command)

            Button("Quick Capture") { quickCapture.show() }
                .keyboardShortcut(.space, modifiers: .option)
        }

        CommandGroup(before: .toolbar) {
            Button("Time Report") { openReportWindow() }
                .keyboardShortcut("r", modifiers: [.command, .shift])

            Divider()

            Picker("View", selection: $mode) {
                Text("List").tag(WorkspaceMode.list)
                Text("Calendar").tag(WorkspaceMode.calendar)
                Text("Split").tag(WorkspaceMode.split)
            }
            .pickerStyle(.inline)

            // SwiftUI does not put one here for us, and the toolbar button was
            // the only way to the sidebar — no menu item, and so no shortcut
            // either, in an app where every other pane has one.
            Button(showsSidebar ? "Hide Sidebar" : "Show Sidebar") {
                showsSidebar.toggle()
            }
            .keyboardShortcut("s", modifiers: [.control, .command])

            Divider()
        }

        CommandMenu("Task") {
            Button("Complete") {
                model.setStatus(.done, for: Array(model.selection))
            }
            .keyboardShortcut(.return, modifiers: .command)
            .disabled(model.selection.isEmpty)

            Button("Show Details") {
                model.inspect(model.selection.first)
            }
            .keyboardShortcut("i", modifiers: .command)
            .disabled(model.selection.count != 1)

            Button("Add Subtask") {
                // The page opens the task and puts the caret in a new line
                // for it; a row called "New Subtask" to be renamed afterwards
                // is what the other interface is left with.
                if WebInterface.isOn {
                    NotificationCenter.default.post(name: .webCommand, object: "addSubtask")
                } else if let id = model.selection.first {
                    model.addSubtask(to: id)
                }
            }
            .keyboardShortcut("s", modifiers: [.command, .shift])
            .disabled(model.selection.count != 1)

            Divider()

            Button("Delete", role: .destructive) {
                model.delete(ids: Array(model.selection))
            }
            .keyboardShortcut(.delete, modifiers: [])
            .disabled(model.selection.isEmpty)
        }

        CommandMenu("Calendar") {
            Button("Day") { model.calendarScale = .day }
                .keyboardShortcut("1", modifiers: [.command, .option])
            Button("3 Days") { model.calendarScale = .threeDay }
                .keyboardShortcut("2", modifiers: [.command, .option])
            Button("Week") { model.calendarScale = .week }
                .keyboardShortcut("3", modifiers: [.command, .option])

            Divider()

            Button("Today") { model.goToToday() }
                .keyboardShortcut("t", modifiers: [.command, .shift])
            Button("Previous") { model.stepCalendar(by: -1) }
                .keyboardShortcut(.leftArrow, modifiers: .option)
            Button("Next") { model.stepCalendar(by: 1) }
                .keyboardShortcut(.rightArrow, modifiers: .option)

            Divider()

            Button("Unschedule Selected Block") {
                if let id = model.selectedBlockID { model.deleteBlock(id) }
            }
            .disabled(model.selectedBlockID == nil)
        }

        CommandGroup(after: .appInfo) {
            Button("Check for Updates…") {
                Task { await updater.checkNow() }
            }
            .disabled(updater.state.isBusy)
        }

        CommandGroup(replacing: .help) {}
    }
}
