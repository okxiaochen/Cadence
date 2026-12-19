import SwiftUI

/// Where the sidebar's visibility is kept.
///
/// It is read by `RootView`, which owns the column, and written by the View
/// menu, which is in the `Scene` and so cannot reach a `@State` inside a view.
/// One key both sides use, rather than a copy each: a mirrored flag is the
/// thing that goes on claiming the sidebar is open for somebody looking at a
/// window without one.
enum SidebarVisibility {
    static let key = "showsSidebar"
}

/// How wide the sidebar's column is allowed to be.
///
/// Named rather than written at the one place that sets it, because the window
/// arithmetic has to know: the width the window grows and shrinks by when the
/// sidebar comes and goes is measured, and a measurement taken while the column
/// is still sliding is not a column width. Anything outside these bounds is a
/// frame of an animation, not an answer.
enum SidebarColumn {
    static let minimumWidth: CGFloat = 180
    static let idealWidth: CGFloat = 220
    static let maximumWidth: CGFloat = 320

    /// Whether a measured width is one worth keeping.
    static func isSettled(_ width: CGFloat) -> Bool {
        (minimumWidth...maximumWidth).contains(width)
    }
}
