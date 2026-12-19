import XCTest
@testable import Cadence

/// Switching layout used to leave the window at whatever the last one needed:
/// `.frame(minWidth:)` lowers the floor, it does not move the window. These
/// cover the arithmetic that decides where it goes instead.
final class WindowWidthTests: XCTestCase {

    func testARememberedWidthIsGivenBack() {
        XCTAssertEqual(
            WindowWidth.wanted(stored: 1_040, for: .list, minimum: 600, available: 1_800),
            1_040
        )
    }

    func testTheFirstTimeEachLayoutHasItsOwnWidth() {
        for mode in WorkspaceMode.allCases {
            XCTAssertEqual(
                WindowWidth.wanted(stored: nil, for: mode, minimum: 600, available: 1_800),
                WindowWidth.first(for: mode)
            )
        }
        XCTAssertLessThan(
            WindowWidth.first(for: .list), WindowWidth.first(for: .split),
            "one pane should not open as wide as two"
        )
    }

    /// A width remembered while the list was on screen cannot hold a split.
    func testTheLayoutsOwnMinimumWinsOverWhatWasRemembered() {
        XCTAssertEqual(
            WindowWidth.wanted(stored: 640, for: .split, minimum: 890, available: 1_800),
            890
        )
    }

    /// ...but it is honoured when the layout can live in it. This is the one
    /// that regressed: SwiftUI re-applied the *old* layout's floor after the
    /// resize, and Calendar → List came back at 890 instead of 640.
    func testAWidthUnderTheOldFloorIsStillHonouredByTheNewLayout() {
        XCTAssertEqual(
            WindowWidth.wanted(stored: 640, for: .list, minimum: 600, available: 1_800),
            640
        )
    }

    func testTheScreenWinsOverEverything() {
        XCTAssertEqual(
            WindowWidth.wanted(stored: 3_000, for: .split, minimum: 890, available: 1_440),
            1_440
        )
    }

    /// A screen too narrow for the layout is still better than an edge that
    /// cannot be reached.
    func testANarrowScreenBeatsTheMinimum() {
        XCTAssertEqual(
            WindowWidth.wanted(stored: nil, for: .split, minimum: 890, available: 800),
            800
        )
    }
}
