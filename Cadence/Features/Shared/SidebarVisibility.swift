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
