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

// MARK: - Window width per layout

/// Remembers how wide the window was in each layout and gives that width back
/// when you return to it.
///
/// `.frame(minWidth:)` lowers the floor when the calendar goes away; it does
/// not move the window. So leaving Split left a single list stretched across a
/// window sized for two panes, and the only way back was to drag the edge by
/// hand — every time.
///
/// Per layout rather than one "narrow" width, because a wide list is a
/// legitimate choice and switching to Split and back should not quietly
/// overrule it.
///
/// The outgoing width is recorded at the moment of the switch rather than on
/// every resize. That needs no window delegate, and it is self-correcting: a
/// width set by dragging — or restored by AppKit's own frame autosave after a
/// relaunch — is whatever is on screen when you switch away, which is exactly
/// what gets written down.
private struct WindowWidthPerMode: NSViewRepresentable {
    var mode: WorkspaceMode
    var minimumWidth: CGFloat

    func makeNSView(context: Context) -> NSView {
        context.coordinator.mode = mode
        return NSView()
    }

    func updateNSView(_ view: NSView, context: Context) {
        let previous = context.coordinator.mode
        guard previous != mode else { return }
        context.coordinator.mode = mode

        // The window is nil during the first layout pass, and SwiftUI has not
        // yet lowered its own minimum size for the new layout.
        DispatchQueue.main.async {
            guard let window = view.window else { return }
            Self.remember(window.frame.width, for: previous)
            Self.restore(mode, on: window, minimumWidth: minimumWidth)
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator {
        var mode: WorkspaceMode = .list
    }

    private static func key(_ mode: WorkspaceMode) -> String {
        "windowWidth.\(mode.rawValue)"
    }

    private static func remember(_ width: CGFloat, for mode: WorkspaceMode) {
        UserDefaults.standard.set(Double(width), forKey: key(mode))
    }

    private static func restore(
        _ mode: WorkspaceMode, on window: NSWindow, minimumWidth: CGFloat
    ) {
        let stored = UserDefaults.standard.double(forKey: key(mode))
        let width = WindowWidth.wanted(
            stored: stored > 0 ? CGFloat(stored) : nil,
            for: mode,
            minimum: minimumWidth,
            available: window.screen?.visibleFrame.width
        )
        guard abs(width - window.frame.width) > 1 else { return }

        NSAnimationContext.runAnimationGroup { _ in
            apply(width, to: window, minimumWidth: minimumWidth, animated: true)
        } completionHandler: {
            // SwiftUI sets its own minimum for the new layout on a pass of its
            // own, and when that lands after ours the window is dragged back to
            // the *old* layout's floor — Calendar to List came back at 890, the
            // width Split needs, instead of the 760 it was asked for. Asserting
            // it again once the animation has finished is after that pass, and
            // when nothing moved the guard above makes it free.
            apply(width, to: window, minimumWidth: minimumWidth, animated: false)
        }
    }

    private static func apply(
        _ width: CGFloat, to window: NSWindow, minimumWidth: CGFloat, animated: Bool
    ) {
        guard abs(width - window.frame.width) > 1 else { return }
        // Ours matches what SwiftUI is about to set from `.frame(minWidth:)`.
        // Without it the old layout's floor is still in force and the call is
        // silently clamped to it.
        window.minSize.width = minimumWidth

        var frame = window.frame
        frame.size.width = width
        if let visible = window.screen?.visibleFrame {
            frame.origin.x = max(visible.minX, min(frame.origin.x, visible.maxX - width))
        }
        window.setFrame(frame, display: true, animate: animated)
    }
}

extension View {
    func remembersWindowWidth(per mode: WorkspaceMode, minimumWidth: CGFloat) -> some View {
        background(WindowWidthPerMode(mode: mode, minimumWidth: minimumWidth))
    }
}
