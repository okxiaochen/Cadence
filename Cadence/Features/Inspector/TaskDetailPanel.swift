import AppKit
import SwiftUI

/// The task detail as a floating utility panel rather than a sidebar column.
///
/// A panel rather than a popover on purpose: detail can be opened from a list
/// row *or* a calendar block, and a block's task is often not in the current
/// list at all — so there is no reliable view to anchor a popover to.
@MainActor
final class TaskDetailPanelController: NSObject, NSWindowDelegate {
    private var panel: NSPanel?
    private let model: AppModel
    private let session: AgentSession
    private let preferences: Preferences

    init(model: AppModel, session: AgentSession, preferences: Preferences) {
        self.model = model
        self.session = session
        self.preferences = preferences
        super.init()
        observe()

        // A panel that hides on deactivate will not show itself while the app
        // is in the background, and detail is opened from exactly there: the
        // URL handler and the menu bar both ask for a task and *then* bring
        // the app forward. Without this the panel was asked for while it could
        // not appear, and nothing asked again — it simply never opened.
        watchClicksOutside()

        activationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.sync() }
        }
    }

    /// Written once in `init` and read once in `deinit`, so reaching them from
    /// a nonisolated `deinit` is safe.
    private nonisolated(unsafe) var activationObserver: (any NSObjectProtocol)?
    private nonisolated(unsafe) var clickMonitor: Any?

    deinit {
        if let activationObserver {
            NotificationCenter.default.removeObserver(activationObserver)
        }
        if let clickMonitor {
            NSEvent.removeMonitor(clickMonitor)
        }
    }

    /// Clicking anywhere outside the panel puts it away, unless the click was
    /// about a task.
    ///
    /// Watching the clicks rather than the views because the view that needs
    /// to report "you clicked the empty part of the list" is a SwiftUI `List`,
    /// which keeps its background clicks to itself — a strip of our own at the
    /// bottom of it was tried and never saw one. An event monitor does not
    /// need to know where the click landed: `clickOutsideClosesPanel` asks
    /// what the click *changed*, and a click that neither re-points the panel
    /// nor asks for a task is what clicking away is.
    private func watchClicksOutside() {
        clickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown]) {
            [weak self] event in
            MainActor.assumeIsolated {
                guard let self, let panel = self.panel, panel.isVisible else { return event }
                guard event.window !== panel else { return event }

                let idBefore = self.model.inspectedID
                let requestsBefore = self.model.inspectRequests
                // After the click has been delivered: the selection it makes,
                // and any detail it asks for, land during that delivery.
                DispatchQueue.main.async { [weak self] in
                    MainActor.assumeIsolated {
                        guard let self else { return }
                        guard AppModel.clickOutsideClosesPanel(
                            idBefore: idBefore,
                            idAfter: self.model.inspectedID,
                            requestsBefore: requestsBefore,
                            requestsAfter: self.model.inspectRequests
                        ) else { return }
                        self.model.inspect(nil)
                    }
                }
                return event
            }
        }
    }

    /// Watches the model directly instead of being driven by a `.task` in the
    /// root view.
    ///
    /// That is how it used to work, and it meant the panel's visibility was
    /// owned by a view *inside the main window*: minimise the window and
    /// SwiftUI stops running the task, so nothing is left to call `hide()` and
    /// the panel sits over whatever you switched to with no way to dismiss it.
    /// A window of its own has to look after itself.
    private func observe() {
        withObservationTracking {
            _ = model.inspectedID
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.sync()
                self.observe()
            }
        }
    }

    /// The request the panel is currently placed for.
    ///
    /// Keyed on `inspectRequests` rather than on the task, because the panel
    /// now follows your selection: repositioning per *task* meant it slid to
    /// the pointer on every click, so reading down a list moved the thing you
    /// were reading. It moves when you ask for a task and stays put otherwise.
    private var placedForRequest: Int?

    func sync() {
        if model.inspectedID == nil { hide() } else { show() }
    }

    private func show() {
        let panel = panel ?? makePanel()
        self.panel = panel

        applyAppearance(to: panel)
        let wasVisible = panel.isVisible

        if !wasVisible || placedForRequest != model.inspectRequests {
            place(panel, animated: wasVisible)
            placedForRequest = model.inspectRequests
        }

        if wasVisible {
            panel.orderFront(nil)
        } else {
            appear(panel)
        }

        attachToWindow(panel)
    }

    /// Hangs the panel off the main window so it goes where that window goes.
    ///
    /// Minimising used to leave it behind — the window went to the Dock and
    /// the detail for one of its tasks stayed on screen, belonging to nothing.
    /// A child window miniaturises and closes with its parent, which is the
    /// relationship this already had in every way except the one that counts.
    ///
    /// Nil parent is normal, not a failure: detail opens from the menu bar
    /// too, and the window may not be open at all.
    private func attachToWindow(_ panel: NSPanel) {
        guard panel.parent == nil, let parent = mainWindow(besides: panel) else { return }
        parent.addChildWindow(panel, ordered: .above)
    }

    private func mainWindow(besides panel: NSPanel) -> NSWindow? {
        NSApp.windows.first { window in
            window !== panel
                && !(window is NSPanel)
                && window.canBecomeMain
                && window.isVisible
        }
    }

    /// Grows out of the click that opened it.
    ///
    /// A panel that simply exists on the next frame reads as a different window
    /// arriving from nowhere; one that expands from the pointer reads as *this
    /// task* opening. The frame is animated as well as the opacity because
    /// fading alone still starts at full size, which is the part that jars.
    private func appear(_ panel: NSPanel) {
        let target = panel.frame
        let shrunk = NSRect(
            x: target.midX - target.width * 0.46,
            y: target.midY - target.height * 0.46,
            width: target.width * 0.92,
            height: target.height * 0.92
        )

        panel.alphaValue = 0
        panel.setFrame(shrunk, display: false)
        panel.orderFront(nil)

        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.16
            // Out of the gate quickly, settling at the end: a linear window
            // animation looks mechanical at this size.
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().alphaValue = 1
            panel.animator().setFrame(target, display: true)
        }
    }

    /// Fades out rather than blinking away, so closing one task and opening
    /// another does not flash.
    private func disappear(_ panel: NSPanel) {
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.12
            context.timingFunction = CAMediaTimingFunction(name: .easeIn)
            panel.animator().alphaValue = 0
        } completionHandler: { [weak panel] in
            guard let panel else { return }
            // Only if nothing reopened it in the meantime.
            if panel.alphaValue == 0 {
                panel.orderOut(nil)
                panel.alphaValue = 1
            }
        }
    }

    /// The window half of the background setting.
    ///
    /// The SwiftUI side paints the material and the wash; a material can only
    /// see through to the desktop if the *window* is non-opaque, and a panel is
    /// opaque with a solid `windowBackgroundColor` until told otherwise. Done
    /// here as well as in `windowBackground` so the panel is right in its first
    /// frame rather than flashing grey and then settling.
    private func applyAppearance(to panel: NSPanel) {
        let appearance = preferences.background
        panel.isOpaque = !appearance.isTranslucent
        panel.backgroundColor = appearance.isTranslucent ? .clear : .windowBackgroundColor
        // Never pin `appearance`: inheriting is what keeps light and dark
        // working when the system switches underneath us.
        panel.appearance = nil
    }

    /// Opens beside whatever was clicked.
    ///
    /// The pointer is the anchor, not the row: detail opens from a list row, a
    /// calendar block, a session bar and the menu bar, and threading a screen
    /// rect out of each of those means a `GeometryReader` per row for a value
    /// that is stale the moment the list scrolls. The click that opened the
    /// panel happened at the pointer, so the pointer *is* where the task is.
    private func place(_ panel: NSPanel, animated: Bool = false) {
        let size = panel.frame.size
        let pointer = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(pointer) }
            ?? NSScreen.main
        guard let visible = screen?.visibleFrame else { return }

        let gap: CGFloat = 16
        // To the right of the pointer, unless it would hang off the screen.
        var x = pointer.x + gap
        if x + size.width > visible.maxX {
            x = pointer.x - gap - size.width
        }
        x = min(max(x, visible.minX + 8), visible.maxX - size.width - 8)

        // Roughly centred on the pointer, then pushed back inside the screen.
        var top = pointer.y + size.height / 3
        top = min(max(top, visible.minY + size.height + 8), visible.maxY - 8)

        let point = CGPoint(x: x, y: top)
        guard animated else {
            panel.setFrameTopLeftPoint(point)
            return
        }
        // Already open and following you to another task: slide rather than
        // teleport, so it stays the same panel rather than looking like a new
        // one at a new place.
        var frame = panel.frame
        frame.origin = CGPoint(x: point.x, y: point.y - frame.height)
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.16
            context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            panel.animator().setFrame(frame, display: true)
        }
    }

    private func hide() {
        guard let panel, panel.isVisible else { return }
        // Detached first: a child window is put back on screen with its
        // parent, so one left attached would reappear on deminiaturise after
        // having been dismissed.
        panel.parent?.removeChildWindow(panel)
        disappear(panel)
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 360, height: 540),
            styleMask: [.titled, .closable, .utilityWindow, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        panel.title = "Details"
        panel.titlebarAppearsTransparent = true
        // The task's own title field is the heading; a titlebar saying
        // "Details" above it is the same thing said twice.
        panel.titleVisibility = .hidden
        panel.isFloatingPanel = true
        // Deliberately *not* `.floating`, which `isFloatingPanel` would
        // otherwise leave it at. Floating outranks other applications, and a
        // task's detail has no business sitting over somebody's terminal.
        // Staying above the window it belongs to is the parent relationship's
        // job (see `attachToWindow`), not the window level's.
        panel.level = .normal
        panel.hidesOnDeactivate = true
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.fullScreenAuxiliary]
        panel.delegate = self

        let root = TaskDetailPanelView()
            .environment(model)
            .environment(session)
            .environment(preferences)

        let hosting = NSHostingView(rootView: root)
        hosting.autoresizingMask = [.width, .height]
        panel.contentView = hosting
        return panel
    }

    func windowWillClose(_ notification: Notification) {
        model.inspect(nil)
    }
}

/// Follows `inspectedID`, so the panel updates when you click a different task
/// instead of needing to be reopened.
struct TaskDetailPanelView: View {
    @Environment(AppModel.self) private var model
    @Environment(Preferences.self) private var preferences

    var body: some View {
        Group {
            if let detail = model.inspectedDetail {
                TaskDetailView(detail: detail)
                    .id(detail.id)
            } else {
                VStack(spacing: 6) {
                    Image(systemName: "square.dashed")
                        .font(.system(size: 26))
                        .foregroundStyle(.tertiary)
                    Text("No task selected").foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(minWidth: 340, minHeight: 420)
        // Escape closes it, the way it closes any other transient surface.
        // Without this the only way out was the close button, which is the
        // whole of "I have to put it away by hand" when the panel is a step
        // in editing rather than something you meant to keep open.
        .onExitCommand { model.inspect(nil) }
        // The same treatment the main window gets, from the same setting, so
        // the panel is part of the app rather than a stock grey utility box.
        // `windowBackground` reaches the panel itself and makes it non-opaque,
        // which is what lets `.behindWindow` blending see anything at all.
        .windowBackground(preferences.background)
    }
}
