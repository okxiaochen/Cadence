import XCTest
@testable import Cadence

/// A missing tag is created rather than refused, which is deliberate — and the
/// bill arrives in the sidebar, where most rows led to an empty list.
final class SidebarTagsTests: XCTestCase {

    private func tag(_ id: String) -> Tag {
        Tag(id: id, name: id, colorHex: "#888888")
    }

    private let all = ["admin", "design", "ops", "music"].map {
        Tag(id: $0, name: $0, colorHex: "#888888")
    }
    private let counts = ["design": 1, "music": 2]

    func testTagsWithNothingInThemAreFoldedAway() {
        let split = SidebarTags.split(all, counts: counts, selected: nil, isExpanded: false)
        XCTAssertEqual(split.shown.map(\.id), ["design", "music"])
        XCTAssertEqual(split.folded.map(\.id), ["admin", "ops"])
    }

    func testTheOrderYouWroteThemInIsKept() {
        let split = SidebarTags.split(all, counts: counts, selected: nil, isExpanded: false)
        XCTAssertEqual(split.shown.map(\.id), ["design", "music"], "not resorted by count")
    }

    /// Otherwise selecting an empty tag would fold the list out from under you,
    /// and a tag created from this very sidebar would vanish as you made it.
    func testTheTagYouAreLookingAtIsNeverFoldedAway() {
        let split = SidebarTags.split(all, counts: counts, selected: "ops", isExpanded: false)
        XCTAssertEqual(split.shown.map(\.id), ["design", "ops", "music"])
        XCTAssertEqual(split.folded.map(\.id), ["admin"])
    }

    func testExpandingShowsEverythingAndFoldsNothing() {
        let split = SidebarTags.split(all, counts: counts, selected: nil, isExpanded: true)
        XCTAssertEqual(split.shown.count, 4)
        XCTAssertTrue(split.folded.isEmpty, "nothing left to offer to expand")
    }

    func testNothingIsOfferedWhenEveryTagIsUsed() {
        let used = ["admin": 1, "design": 1, "ops": 1, "music": 1]
        let split = SidebarTags.split(all, counts: used, selected: nil, isExpanded: false)
        XCTAssertTrue(split.folded.isEmpty)
        XCTAssertEqual(split.shown.count, 4)
    }
}
