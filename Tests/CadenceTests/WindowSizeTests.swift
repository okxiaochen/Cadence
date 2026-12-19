import XCTest
@testable import Cadence

/// Switching layout used to leave the window at whatever the last one needed:
/// `.frame(minWidth:)` lowers the floor, it does not move the window. These
/// cover the arithmetic that decides where it goes instead.
///
/// Width is remembered as the *detail's*, which is what gives the sidebar its
/// own space rather than borrowing the list's. Height is the window's.
final class WindowSizeTests: XCTestCase {

    private func size(
        width: CGFloat? = nil,
        height: CGFloat? = nil,
        mode: WorkspaceMode,
        sidebar: CGFloat = 0,
        minimumWidth: CGFloat = 420,
        available: CGSize? = CGSize(width: 2_400, height: 1_400)
    ) -> CGSize {
        WindowSize.window(
            storedDetailWidth: width, storedHeight: height, for: mode,
            sidebar: sidebar, minimumWidth: minimumWidth, available: available
        )
    }

    func testARememberedSizeIsGivenBack() {
        XCTAssertEqual(
            size(width: 1_040, height: 720, mode: .list),
            CGSize(width: 1_040, height: 720)
        )
    }

    func testTheFirstTimeEachLayoutHasItsOwnSize() {
        for mode in WorkspaceMode.allCases {
            XCTAssertEqual(size(mode: mode), WindowSize.first(for: mode))
        }
        XCTAssertLessThan(
            WindowSize.first(for: .list).width, WindowSize.first(for: .split).width,
            "one pane should not open as wide as two"
        )
    }

    // MARK: - Height is remembered too

    /// The complaint this exists for: a list sized short, then a split made
    /// tall, used to come back to the list at the split's height. Only the
    /// width was ever being kept.
    func testEachLayoutKeepsItsOwnHeight() {
        XCTAssertEqual(size(width: 900, height: 620, mode: .list).height, 620)
        XCTAssertEqual(size(width: 1_400, height: 900, mode: .split).height, 900)
    }

    func testAWindowIsNeverShorterThanTheFloor() {
        XCTAssertEqual(size(width: 900, height: 120, mode: .list).height, WindowSize.minimumHeight)
    }

    /// A layout sized before heights were kept has a width and no height. It
    /// should open at its own, not at nothing.
    func testAWidthWithoutAHeightOpensAtTheLayoutsOwn() {
        XCTAssertEqual(
            size(width: 900, mode: .calendar).height,
            WindowSize.first(for: .calendar).height
        )
    }

    // MARK: - The sidebar's own space

    /// Reopening the sidebar used to take the room out of the list. Showing it
    /// must widen the *window* by exactly the column, leaving the detail at the
    /// width it was sized to.
    func testShowingTheSidebarWidensTheWindowRatherThanSqueezingTheList() {
        let closed = size(width: 700, height: 700, mode: .list)
        let open = size(width: 700, height: 700, mode: .list, sidebar: 220, minimumWidth: 640)
        XCTAssertEqual(closed.width, 700)
        XCTAssertEqual(open.width, 920)
        XCTAssertEqual(
            WindowSize.detailWidth(ofWindow: open.width, sidebar: 220),
            WindowSize.detailWidth(ofWindow: closed.width, sidebar: 0),
            "the list keeps the width you gave it either way"
        )
        XCTAssertEqual(open.height, closed.height, "the sidebar is not a height")
    }

    /// And the reverse: hiding it gives the room back to the screen, not to the
    /// list, so coming back lands where you left.
    func testHidingTheSidebarTakesItsSpaceWithIt() {
        let detail = WindowSize.detailWidth(ofWindow: 920, sidebar: 220)
        XCTAssertEqual(detail, 700)
        XCTAssertEqual(size(width: detail, height: 700, mode: .list).width, 700)
    }

    /// A width is remembered per layout, so the sidebar being open or shut when
    /// you left does not change what you come back to.
    func testWhatIsRememberedDoesNotDependOnTheSidebar() {
        XCTAssertEqual(
            WindowSize.detailWidth(ofWindow: 1_000, sidebar: 220),
            WindowSize.detailWidth(ofWindow: 780, sidebar: 0)
        )
    }

    // MARK: - Clamping

    /// A width remembered while the list was on screen cannot hold a split.
    func testTheLayoutsOwnMinimumWinsOverWhatWasRemembered() {
        XCTAssertEqual(size(width: 640, height: 700, mode: .split, minimumWidth: 890).width, 890)
    }

    /// ...but it is honoured when the layout can live in it. This is the one
    /// that regressed: SwiftUI re-applied the *old* layout's floor after the
    /// resize, and Calendar → List came back at 890 instead of 640.
    func testAWidthUnderTheOldFloorIsStillHonouredByTheNewLayout() {
        XCTAssertEqual(size(width: 640, height: 700, mode: .list).width, 640)
    }

    func testTheScreenWinsOverEverything() {
        let got = size(
            width: 3_000, height: 3_000, mode: .split, sidebar: 220, minimumWidth: 890,
            available: CGSize(width: 1_440, height: 900)
        )
        XCTAssertEqual(got, CGSize(width: 1_440, height: 900))
    }

    /// A screen too small for the layout is still better than an edge that
    /// cannot be reached.
    func testANarrowScreenBeatsTheMinimum() {
        XCTAssertEqual(
            size(mode: .split, minimumWidth: 890, available: CGSize(width: 800, height: 1_400)).width,
            800
        )
    }

    // MARK: - What counts as a sidebar width

    /// The one that was actually wrong: a 110pt frame of the slide was taken
    /// for the column, so the width stored for the list was 70pt short and the
    /// list came back wider than it was put away.
    func testAMidSlideWidthIsNotAColumnWidth() {
        XCTAssertFalse(SidebarColumn.isSettled(0))
        XCTAssertFalse(SidebarColumn.isSettled(110))
        XCTAssertFalse(SidebarColumn.isSettled(400))
        XCTAssertTrue(SidebarColumn.isSettled(SidebarColumn.minimumWidth))
        XCTAssertTrue(SidebarColumn.isSettled(SidebarColumn.idealWidth))
        XCTAssertTrue(SidebarColumn.isSettled(SidebarColumn.maximumWidth))
    }

    /// A width stored under a bad sidebar reading is wrong by exactly the
    /// difference, which is what made this visible rather than subtle.
    func testAWrongSidebarWidthMovesTheListByThatMuch() {
        let honest = WindowSize.detailWidth(ofWindow: 820, sidebar: 180)
        let duringTheSlide = WindowSize.detailWidth(ofWindow: 820, sidebar: 110)
        XCTAssertEqual(duringTheSlide - honest, 70)
    }

    /// A window narrower than the sidebar leaves nothing, not a negative.
    func testDetailNeverGoesNegative() {
        XCTAssertEqual(WindowSize.detailWidth(ofWindow: 100, sidebar: 220), 0)
    }
}
