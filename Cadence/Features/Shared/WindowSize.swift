import CoreGraphics

/// How big the window should be.
///
/// Each layout keeps its own size, because they are not alternative views of
/// one thing — a list you have narrowed to read and a week you have made tall
/// enough to see the evening are two different windows that happen to share a
/// title bar. Going to another layout and back should give you yours, not the
/// other one's.
///
/// The **width** remembered is the detail's — the list or the calendar — not
/// the window's. The sidebar is added to it or taken off it, which is what
/// makes showing and hiding the sidebar leave the list alone instead of
/// squeezing it: the sidebar gets its own space rather than borrowing the
/// list's. It also means a width remembered with the sidebar open still means
/// the same thing when you come back to it with the sidebar shut.
///
/// The **height** is the window's, since nothing is stacked above or below the
/// panes that only one layout has.
///
/// Separated from the AppKit that moves the window so the arithmetic — which
/// is where the clamping lives — can be checked without one.
enum WindowSize {

    /// The shortest window worth showing. Matches `RootView`'s own floor.
    static let minimumHeight: CGFloat = 560

    /// What each layout opens at the first time, before you have sized it
    /// yourself: enough for the panes it carries and no more. Width is the
    /// detail's, not the window's.
    static func first(for mode: WorkspaceMode) -> CGSize {
        switch mode {
        case .list: CGSize(width: 560, height: 640)
        case .calendar: CGSize(width: 900, height: 760)
        case .split: CGSize(width: 1_080, height: 760)
        }
    }

    /// `minimumWidth` wins over a remembered width, because a width remembered
    /// while a narrower layout was on screen cannot hold a wider one.
    /// `available` wins over both: a window larger than the screen has an edge
    /// you cannot reach.
    static func window(
        storedDetailWidth: CGFloat?,
        storedHeight: CGFloat?,
        for mode: WorkspaceMode,
        sidebar: CGFloat,
        minimumWidth: CGFloat,
        available: CGSize?
    ) -> CGSize {
        let opening = first(for: mode)

        var width = max((storedDetailWidth ?? opening.width) + sidebar, minimumWidth)
        var height = max(storedHeight ?? opening.height, minimumHeight)

        if let available {
            width = min(width, available.width)
            height = min(height, available.height)
        }
        return CGSize(width: width, height: height)
    }

    /// The part of the window that is not the sidebar, which is the part worth
    /// remembering.
    static func detailWidth(ofWindow width: CGFloat, sidebar: CGFloat) -> CGFloat {
        max(0, width - sidebar)
    }
}
