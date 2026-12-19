import AppKit
import SwiftUI

/// Blurred desktop behind the window.
///
/// `.behindWindow` blending is what produces the frosted look — the material
/// samples what is actually behind the window, so it only works once the window
/// itself is non-opaque (see `TranslucentWindow`).
struct VisualEffectBackground: NSViewRepresentable {
    var material: NSVisualEffectView.Material = .underWindowBackground

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.blendingMode = .behindWindow
        view.state = .active
        view.material = material
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {
        view.material = material
    }
}

/// Makes the hosting window non-opaque so the material above can see through it.
///
/// A SwiftUI `Window` has no API for this, so the window is reached through the
/// view hierarchy. Harmless when translucency is off — the flags are simply set
/// back.
private struct TranslucentWindow: NSViewRepresentable {
    var isTranslucent: Bool

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        apply(to: view)
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        apply(to: view)
    }

    private func apply(to view: NSView) {
        // The window is nil during the first layout pass.
        DispatchQueue.main.async {
            guard let window = view.window else { return }
            window.isOpaque = !isTranslucent
            window.backgroundColor = isTranslucent ? .clear : .windowBackgroundColor
        }
    }
}

/// Makes the split view's sidebar column use the same material as the rest of
/// the window.
///
/// AppKit gives that column its own `NSVisualEffectView` with the `.sidebar`
/// material, which sits *below* the SwiftUI `List` — so hiding the list's own
/// background does not reach it, and the sidebar stays a different shade from
/// everything beside it. The only way to it is up the view hierarchy.
private struct MatchSidebarMaterial: NSViewRepresentable {
    var appearance: BackgroundAppearance

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        apply(from: view)
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        apply(from: view)
    }

    private func apply(from view: NSView) {
        // The hierarchy does not exist during the first layout pass.
        DispatchQueue.main.async {
            var ancestor = view.superview
            while let current = ancestor {
                if let effect = current as? NSVisualEffectView {
                    effect.material = appearance.material
                    // Never pin an appearance: inheriting from the window is
                    // what keeps light and dark mode working.
                    effect.appearance = nil
                    // Otherwise the sidebar dims when the window loses focus
                    // and the mismatch is back whenever the app is not front.
                    effect.state = .active
                    return
                }
                ancestor = current.superview
            }
        }
    }
}

extension View {
    /// Gives the sidebar exactly the treatment the window gets: the same
    /// material, and the same wash of window colour over it.
    ///
    /// Setting only the material left the sidebar showing far more of the
    /// desktop than the rest of the window, because the wash is what most of
    /// the opacity comes from. The material is *covered* rather than hidden —
    /// hiding an `NSVisualEffectView` takes its whole subtree with it, and the
    /// sidebar's list is one of its subviews.
    func matchesWindowMaterial(_ appearance: BackgroundAppearance) -> some View {
        background {
            Color(nsColor: .windowBackgroundColor)
                .opacity(appearance.isTranslucent ? appearance.washOpacity : 1)
                .ignoresSafeArea()
        }
        .background(MatchSidebarMaterial(appearance: appearance))
    }
}

// MARK: - The modifier views use

extension View {
    /// Applies the user's chosen background: a solid colour, or a frosted
    /// material with an adjustable amount of solid colour laid over it.
    func windowBackground(_ appearance: BackgroundAppearance) -> some View {
        background {
            ZStack {
                if appearance.isTranslucent {
                    VisualEffectBackground(material: appearance.material)
                    // The wash is what makes the slider mean something: at full
                    // opacity the frost is invisible, at zero it is pure glass.
                    Color(nsColor: .windowBackgroundColor)
                        .opacity(appearance.washOpacity)
                } else {
                    Color(nsColor: .windowBackgroundColor)
                }
            }
            .ignoresSafeArea()
        }
        .background(TranslucentWindow(isTranslucent: appearance.isTranslucent))
    }
}

/// What the window looks like behind its content.
struct BackgroundAppearance: Equatable {
    var style: BackgroundStyle
    /// 0 = clear glass, 1 = solid. Only meaningful when translucent.
    var opacity: Double

    var isTranslucent: Bool { style != .solid }

    var material: NSVisualEffectView.Material {
        switch style {
        case .solid: .windowBackground
        case .frosted: .underWindowBackground
        case .vibrant: .sidebar
        // Not `.hudWindow`: that one forces a dark appearance whatever the
        // system is set to, and it is applied to views we do not own.
        case .glass: .fullScreenUI
        }
    }

    /// Never fully clear: text over a bare desktop is unreadable, so the slider
    /// bottoms out at a thin wash rather than at nothing.
    var washOpacity: Double {
        let amount = min(1, max(0, opacity))
        return 0.12 + amount * 0.88
    }
}

enum BackgroundStyle: String, CaseIterable, Identifiable {
    case solid, frosted, vibrant, glass

    var id: String { rawValue }

    var title: String {
        switch self {
        case .solid: "Solid"
        case .frosted: "Frosted"
        case .vibrant: "Vibrant"
        case .glass: "Glass"
        }
    }
}

private extension Double {
    func clamped() -> Double { min(1, max(0, self)) }
}

/// Quietens the divider AppKit draws between the split view's columns.
///
/// `NSSplitView` paints it itself and exposes no colour, so the only lever is
/// the style. `.thin` is a hairline that takes the window's separator colour,
/// which is far less assertive than the default once the two sides share a
/// background.
struct QuietSplitDivider: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        apply(from: view)
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        apply(from: view)
    }

    private func apply(from view: NSView) {
        DispatchQueue.main.async {
            var ancestor = view.superview
            while let current = ancestor {
                if let split = current as? NSSplitView {
                    split.dividerStyle = .thin
                    return
                }
                ancestor = current.superview
            }
        }
    }
}

// MARK: - Light / dark

/// Whether the app follows the system appearance or pins one.
///
/// Applied to `NSApp` rather than to a view: a SwiftUI `.preferredColorScheme`
/// reaches the view tree but leaves the titlebar, menus and every panel we open
/// on the system setting, which looks broken rather than deliberate.
enum AppAppearance: String, CaseIterable, Identifiable {
    case system, light, dark

    var id: String { rawValue }

    var title: String {
        switch self {
        case .system: "System"
        case .light: "Light"
        case .dark: "Dark"
        }
    }

    var nsAppearance: NSAppearance? {
        switch self {
        case .system: nil
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        }
    }

    @MainActor
    func apply() {
        NSApp.appearance = nsAppearance
    }
}

/// The detail pane's own background.
///
/// A window that is one flat grey from edge to edge reads as unfinished — the
/// recurring note has been that it looks functional rather than considered,
/// and "too many surfaces" is only half the story. One deliberate step between
/// the sidebar and the content is what the system's own apps do, and it is the
/// difference between a window and a wall.
///
/// Solid backgrounds only: over a material this would be an opaque hole
/// straight through the translucency, which is the trap `WindowChrome` already
/// documents twice.
extension View {
    @ViewBuilder
    func detailBackground(_ appearance: BackgroundAppearance) -> some View {
        if appearance.isTranslucent {
            self
        } else {
            background(Color(nsColor: .textBackgroundColor).ignoresSafeArea())
        }
    }
}

// MARK: - Window width

/// Gives each layout its own width, and the sidebar its own space.
///
/// Two rules, both about the window moving rather than the panes being
/// squeezed:
///
/// - Showing or hiding the sidebar changes the **window's** width by the
///   sidebar's, so the list keeps the width you gave it. It used to keep the
///   window still and take the room out of the list, which made opening the
///   sidebar feel like being charged for it.
/// - Each layout remembers its own detail width and gets it back. Not one
///   "narrow" width: a wide list is a legitimate choice and a round trip
///   through Split should not quietly overrule it.
///
/// The outgoing width is written down at the moment of the switch, which needs
/// no window delegate and is self-correcting: whatever is on screen when you
/// switch away is what gets recorded, including a width you dragged or one
/// AppKit's frame autosave restored after a relaunch.
private struct WindowSizing: NSViewRepresentable {
    var mode: WorkspaceMode
    var sidebarWidth: CGFloat
    var isSidebarVisible: Bool
    var minimumWidth: CGFloat

    func makeNSView(context: Context) -> NSView {
        let view = TrackingView()
        let was = context.coordinator
        was.mode = mode
        was.isSidebarVisible = isSidebarVisible
        was.sidebarWidth = sidebarWidth
        view.onMovedToWindow = { [weak was] window in was?.watch(window) }
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        let was = context.coordinator
        was.sidebarWidth = sidebarWidth
        let modeChanged = was.mode != mode
        let sidebarChanged = was.isSidebarVisible != isSidebarVisible
        guard modeChanged || sidebarChanged else { return }

        // Read before anything else moves: SwiftUI applies the incoming
        // layout's minimum in this same update, and the resize that causes is
        // reported against the layout we are switching *to*. Taken afterwards
        // it is that floor, not the size you left.
        let stored = modeChanged
            ? (was.recorded(for: mode) ?? Self.remembered(for: mode))
            : was.recorded(for: mode)

        was.mode = mode
        was.isSidebarVisible = isSidebarVisible
        was.isSwitching = true

        // The window is nil during the first layout pass, and SwiftUI has not
        // yet lowered its own minimum size for the new layout.
        DispatchQueue.main.async {
            guard let window = view.window else {
                was.isSwitching = false
                return
            }

            let size = WindowSize.window(
                storedDetailWidth: stored?.width,
                storedHeight: stored?.height,
                for: mode,
                sidebar: isSidebarVisible ? sidebarWidth : 0,
                minimumWidth: minimumWidth,
                available: window.screen?.visibleFrame.size
            )
            Self.apply(size, to: window, minimumWidth: minimumWidth)

            // SwiftUI sets its own minimum for the new layout on a pass of its
            // own, and when that lands after ours the window is dragged back to
            // the *old* layout's floor — Calendar to List came back at 890, the
            // width Split needs, instead of the 760 it was asked for.
            DispatchQueue.main.async {
                Self.apply(size, to: window, minimumWidth: minimumWidth)
                was.isSwitching = false
                was.recordNow(window)
            }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    /// Reports the window it lands in, which `NSViewRepresentable` has no
    /// callback for — the view has no window during `makeNSView`.
    private final class TrackingView: NSView {
        var onMovedToWindow: ((NSWindow) -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window { onMovedToWindow?(window) }
        }
    }

    /// Records the window's size as it changes, against the layout on screen at
    /// the time.
    ///
    /// Reading the frame at the moment of a switch cannot work: SwiftUI has
    /// already moved the window to fit the layout you are going *to*. Watching
    /// the resize is the only point at which the size and the layout it belongs
    /// to are both true.
    final class Coordinator {
        var mode: WorkspaceMode = .list
        var isSidebarVisible = true
        var sidebarWidth: CGFloat = SidebarColumn.idealWidth

        /// Resizes during a switch belong to no layout: they are SwiftUI
        /// applying the incoming floor and us putting the window where it
        /// should be. Recording them would overwrite the size we are in the
        /// middle of restoring, with the floor we are restoring it *from*.
        var isSwitching = false

        private var sizes: [WorkspaceMode: CGSize] = [:]
        private var observer: NSObjectProtocol?

        func watch(_ window: NSWindow) {
            guard observer == nil else { return }
            record(window)
            observer = NotificationCenter.default.addObserver(
                forName: NSWindow.didResizeNotification, object: window, queue: .main
            ) { [weak self] note in
                guard let window = note.object as? NSWindow else { return }
                self?.record(window)
            }
        }

        deinit {
            if let observer { NotificationCenter.default.removeObserver(observer) }
        }

        func recordNow(_ window: NSWindow) { record(window) }

        private func record(_ window: NSWindow) {
            guard !isSwitching else { return }
            let sidebar = isSidebarVisible ? sidebarWidth : 0
            let size = CGSize(
                width: WindowSize.detailWidth(ofWindow: window.frame.width, sidebar: sidebar),
                height: window.frame.height
            )
            sizes[mode] = size
            WindowSizing.remember(size, for: mode)
        }

        func recorded(for mode: WorkspaceMode) -> CGSize? { sizes[mode] }
    }

    private static func widthKey(_ mode: WorkspaceMode) -> String {
        "windowDetailWidth.\(mode.rawValue)"
    }

    private static func heightKey(_ mode: WorkspaceMode) -> String {
        "windowHeight.\(mode.rawValue)"
    }

    static func remember(_ size: CGSize, for mode: WorkspaceMode) {
        UserDefaults.standard.set(Double(size.width), forKey: widthKey(mode))
        UserDefaults.standard.set(Double(size.height), forKey: heightKey(mode))
    }

    /// `nil` for a layout you have not sized yet, so it opens at its own size
    /// rather than inheriting the one you left.
    private static func remembered(for mode: WorkspaceMode) -> CGSize? {
        let width = UserDefaults.standard.double(forKey: widthKey(mode))
        let height = UserDefaults.standard.double(forKey: heightKey(mode))
        guard width > 0 else { return nil }
        return CGSize(width: width, height: height > 0 ? height : WindowSize.first(for: mode).height)
    }

    /// Not animated. It was, and the animation *was* the stutter: the detail
    /// view swapped at the old size and then slid to the new one a fifth of a
    /// second later, which reads as the window catching up with itself. Snapped
    /// inside the same runloop turn it is one frame behind the swap.
    ///
    /// The window grows from its top-left, the corner that does not move when
    /// you drag any of the others — resizing about the centre would walk the
    /// window across the screen every time you changed layout.
    private static func apply(_ size: CGSize, to window: NSWindow, minimumWidth: CGFloat) {
        guard abs(size.width - window.frame.width) > 1
                || abs(size.height - window.frame.height) > 1 else { return }
        // Ours matches what SwiftUI is about to set from `.frame(minWidth:)`.
        // Without it the old layout's floor is still in force and the call is
        // silently clamped to it.
        window.minSize.width = minimumWidth

        var frame = window.frame
        frame.origin.y += frame.size.height - size.height
        frame.size = size
        if let visible = window.screen?.visibleFrame {
            frame.origin.x = max(visible.minX, min(frame.origin.x, visible.maxX - size.width))
            frame.origin.y = max(visible.minY, min(frame.origin.y, visible.maxY - size.height))
        }
        window.setFrame(frame, display: true)
    }
}

extension View {
    func sizesWindow(
        for mode: WorkspaceMode,
        sidebarWidth: CGFloat,
        isSidebarVisible: Bool,
        minimumWidth: CGFloat
    ) -> some View {
        background(WindowSizing(
            mode: mode,
            sidebarWidth: sidebarWidth,
            isSidebarVisible: isSidebarVisible,
            minimumWidth: minimumWidth
        ))
    }
}
