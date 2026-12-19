import CoreGraphics

/// How wide the window should be for a layout.
///
/// Separated from the AppKit that moves the window so the arithmetic — which
/// is where the clamping lives — can be checked without one.
enum WindowWidth {

    /// What each layout opens at the first time, before you have sized it
    /// yourself: enough for the panes it carries and no more.
    static func first(for mode: WorkspaceMode) -> CGFloat {
        switch mode {
        case .list: 760
        case .calendar: 1_100
        case .split: 1_280
        }
    }

    /// `minimum` wins over a remembered width, because a width remembered
    /// while a narrower layout was on screen cannot hold a wider one.
    /// `available` wins over both: a window wider than the screen has an edge
    /// you cannot reach.
    static func wanted(
        stored: CGFloat?,
        for mode: WorkspaceMode,
        minimum: CGFloat,
        available: CGFloat?
    ) -> CGFloat {
        var width = max(stored ?? first(for: mode), minimum)
        if let available { width = min(width, available) }
        return width
    }
}
