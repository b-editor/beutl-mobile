import SwiftUI

/// Where the rows of the feed are on the screen, to keep the text being read in its place when earlier turns come in
/// above it.
///
/// A scroll view keeps its distance from the top of its content, so rows put in front push the others down. There is
/// no telling how far: rows of a lazy stack that are not laid out yet count with a guess. But SwiftUI lays the feed out
/// around one row when a `ScrollPosition` says where on the screen that row goes, and it can go where it is. A finger
/// on the feed, or the fling it left, would undo that, so earlier turns wait until the feed rests.
@MainActor
final class TranscriptPlace {
    /// What a row tells of its place.
    struct Row: Equatable {
        /// Where the row is, from the top of the part of the screen that shows the feed.
        var frame: CGRect
        /// The row the feed begins with, which changes as earlier turns go in. SwiftUI tells that they push a row away,
        /// but not that it puts the row back, unless something differs from before.
        var first: AgentRow.ID?
    }

    /// Whether nothing moves the feed: no finger, no fling, no animation.
    var isResting = true
    /// The height of the part of the screen that shows the feed.
    var height: CGFloat = 0
    /// The rows that are laid out, on the screen and next to it.
    var rows: [AgentRow.ID: Row] = [:]

    /// Whether the row ends on the screen.
    func showsEnd(of id: AgentRow.ID?) -> Bool {
        guard let row = id.flatMap({ rows[$0] }) else { return false }
        return row.frame.maxY > 0 && row.frame.maxY <= height
    }

    /// A row on the screen, and the point at which it meets the screen: as far down the row as down the screen, as a
    /// fraction of their heights. `ScrollPosition(id:anchor:)` puts the row there. Nil while no row is on the screen.
    var rowOnScreen: (id: AgentRow.ID, anchor: UnitPoint)? {
        // The nearer the point is to the top, the less it matters that the row grows, as a reply being written does.
        rows.filter { $0.value.frame.maxY > 0 && $0.value.frame.minY < height && $0.value.frame.height != height }
            .map { (id: $0.key, anchor: UnitPoint(x: 0, y: $0.value.frame.minY / (height - $0.value.frame.height))) }
            .min { abs($0.anchor.y) < abs($1.anchor.y) }
    }
}

extension ScrollPosition {
    /// Wherever the user scrolled to.
    static var leftByUser: ScrollPosition {
        var position = ScrollPosition()
        position.isPositionedByUser = true
        return position
    }
}
