import Foundation

/// Which tags the sidebar shows, and in what order.
///
/// A new label costing nothing is deliberate — `TodoRepository` creates a
/// missing tag rather than refusing — and the bill arrives in the sidebar: a
/// column where most of the rows lead to an empty list, pushing the ones you
/// use off the bottom of the window.
///
/// So the empty ones are gathered behind a single row instead of deleted or
/// hidden. They are still there to rename or throw away, and a tag you are
/// *looking at* is never folded away underneath you, however empty it is.
enum SidebarTags {

    struct Split {
        var shown: [Tag]
        var folded: [Tag]
    }

    static func split(
        _ tags: [Tag],
        counts: [String: Int],
        selected: String?,
        isExpanded: Bool
    ) -> Split {
        guard !isExpanded else { return Split(shown: tags, folded: []) }
        var shown: [Tag] = []
        var folded: [Tag] = []
        for tag in tags {
            if counts[tag.id, default: 0] > 0 || tag.id == selected {
                shown.append(tag)
            } else {
                folded.append(tag)
            }
        }
        return Split(shown: shown, folded: folded)
    }
}
