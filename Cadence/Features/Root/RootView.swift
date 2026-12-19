import SwiftUI

/// How the one workspace is laid out.
///
/// There used to be three workspaces — Chat, Knowledge, Schedule — and the
/// order was the claim the app made about itself: a companion that happened to
/// hold your calendar. The companion is gone, so the claim is gone with it, and
/// what is left is what the app was actually used for. A picker over a single
/// choice is not a picker, so the workspace switcher went too.
enum WorkspaceMode: String, CaseIterable, Identifiable, Hashable {
    case list, calendar, split

    var id: String { rawValue }

    var title: String {
        switch self {
        case .list: "List"
        case .calendar: "Calendar"
        case .split: "Split"
        }
    }

    var symbolName: String {
        switch self {
        case .list: "list.bullet"
        case .calendar: "calendar.day.timeline.left"
        case .split: "rectangle.split.2x1"
        }
    }
}

struct RootView: View {
    @Environment(AppModel.self) private var model
    @Environment(Preferences.self) private var preferences
    @Environment(NotificationService.self) private var notifications
    @Environment(\.undoManager) private var undoManager

    @State private var detailPanel: TaskDetailPanelController?

    @AppStorage("workspaceMode") private var mode: WorkspaceMode = .list

    /// Owned here so the window's minimum width can stop reserving room for a
    /// column that is not on screen — and stored, so the View menu can toggle
    /// it from outside this view and so it is still away in the morning if you
    /// put it away tonight. `@AppStorage` rather than a `@State` the menu
    /// cannot see: two copies of one fact would disagree the first time either
    /// side changed it.
    @AppStorage(SidebarVisibility.key) private var showsSidebar = true

    /// Measured rather than assumed, because the column is draggable. This is
    /// the width the window grows and shrinks by when the sidebar comes and
    /// goes, so guessing it would make the list drift a little every time.
    @State private var sidebarWidth: CGFloat = 220

    var body: some View {
        @Bindable var model = model

        NavigationSplitView(columnVisibility: columns) {
            sidebar
                .matchesWindowMaterial(preferences.background)
                .background(QuietSplitDivider())
                .background {
                    GeometryReader { proxy in
                        Color.clear.onChange(of: proxy.size.width, initial: true) { _, width in
                            // Only a settled column counts. The sidebar slides
                            // in and out, and every frame of that slide is
                            // reported here — one of them was 110pt, which went
                            // into the stored width and came back as a list
                            // 70pt wider than the one that was put away.
                            if SidebarColumn.isSettled(width) { sidebarWidth = width }
                        }
                    }
                }
        } detail: {
            detail
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .detailBackground(preferences.background)
                .toolbar { toolbar }
                .safeAreaInset(edge: .top, spacing: 0) {
                    UpdateBanner()
                }
        }
        .frame(minWidth: minimumWindowWidth, minHeight: 560)
        .sizesWindow(
            for: mode,
            sidebarWidth: sidebarWidth,
            isSidebarVisible: isSidebarVisible,
            minimumWidth: minimumWindowWidth
        )
        // Always hidden. The toolbar's own material is a different shade from
        // the window in every mode, and it is the one band that spans the full
        // width, so the mismatch is the first thing the eye finds.
        .toolbarBackground(.hidden, for: .windowToolbar)
        .windowBackground(preferences.background)
        .onAppear {
            model.undoManager = undoManager
            model.publishToCalendar()
            model.scheduleRemindersSync()
        }
        // Reminders are rebuilt from the agenda whenever it changes, so a
        // rescheduled block can never leave a stale alert behind.
        .task(id: model.agendaItems) {
            await notifications.reschedule(from: model.agendaItems)
        }
        .task(id: model.inspectedID) {
            if detailPanel == nil {
                detailPanel = TaskDetailPanelController(
                    model: model, preferences: preferences
                )
            }
            detailPanel?.sync()
        }
        .onChange(of: undoManager) { _, newValue in model.undoManager = newValue }
        .alert(
            "Something went wrong",
            isPresented: Binding(
                get: { model.errorMessage != nil },
                set: { if !$0 { model.errorMessage = nil } }
            ),
            presenting: model.errorMessage
        ) { _ in
            Button("OK", role: .cancel) { model.errorMessage = nil }
        } message: { message in
            Text(message)
        }
    }

    private var sidebar: some View { SidebarView() }

    @ViewBuilder
    private var detail: some View {
        switch mode {
        case .list:
            TodoListView()
        case .calendar:
            CalendarView(isWholeDetail: true)
        case .split:
            // Planning mode: drag from the list on the left onto the grid.
            PaneSplit(storageKey: "splitLeadingWidth") {
                TodoListView()
            } trailing: {
                CalendarView()
            }
        }
    }

    /// `.automatic` resolves to showing it in a two-column split, so anything
    /// that is not explicitly "detail only" counts as on screen.
    private var columns: Binding<NavigationSplitViewVisibility> {
        Binding(
            get: { showsSidebar ? .all : .detailOnly },
            set: { showsSidebar = $0 != .detailOnly }
        )
    }

    private var isSidebarVisible: Bool { showsSidebar }

    /// The window's minimum tracks what is actually on screen. A fixed 900 was
    /// narrower than Split mode alone needs, so the panes overlapped instead of
    /// the window growing.
    private var minimumWindowWidth: CGFloat {
        // The sidebar's own minimum column width, from `SidebarView` — and
        // nothing at all once it is put away, which is the point of putting it
        // away. Reserving its 180pt regardless left a window that could not be
        // narrowed past a column it was not showing.
        let sidebar: CGFloat = isSidebarVisible ? 180 : 0
        let content: CGFloat = mode == .split ? PaneSplitMetrics.minimumWidth : 420
        return sidebar + content
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        // Pinned to the trailing edge rather than left to `.automatic`, which
        // packs it against whatever is on the leading side — so the layout
        // switcher sat tight against the list's name, reading as part of it.
        ToolbarItemGroup(placement: .primaryAction) {
            Spacer()
            Picker("Mode", selection: $mode) {
                ForEach(WorkspaceMode.allCases) { mode in
                    Label(mode.title, systemImage: mode.symbolName).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
        }
    }
}
