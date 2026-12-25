import SwiftUI

/// Where the rows of the feed are on the screen, to keep the text being read in its place when earlier activity comes
/// in above it.
///
/// A scroll view keeps its distance from the top of its content, so rows put in front push the others down. There is
/// no telling how far: rows of a lazy stack that are not laid out yet count with a guess. But SwiftUI lays the feed out
/// around one row when a `ScrollPosition` says where on the screen that row goes, and it can go where it is. So can a
/// step of a turn's open work, inside the row of that work. A finger on the feed, or the fling it left, would undo
/// that, so earlier activity waits until the feed rests.
@MainActor
final class TranscriptPlace {
    /// What a row tells of its place.
    struct Row: Equatable {
        /// Where the row is, from the top of the part of the screen that shows the feed.
        var frame: CGRect
        /// The number of the layout. SwiftUI tells that what goes in pushes a row away, but not that it puts the row
        /// back, unless something differs from before.
        var layout = 0
    }

    /// What can be kept in its place: a row of the feed, or a step inside its first row.
    struct Line: Equatable {
        var id: String
        /// The ID of what lays the step out, its turn's work or its group of calls. Nil for a row.
        var layout: String?
    }

    /// Whether nothing moves the feed: no finger, no fling, no animation.
    var isResting = true
    /// The size of the part of the screen that shows the feed.
    var size = CGSize.zero
    /// The rows that are laid out, on the screen and next to it.
    var rows: [AgentRow.ID: Row] = [:]
    /// Where the steps of open work are in the first row, while they tell. Only that row can get steps above those it
    /// has, as only the first turn can miss its start.
    var steps: [AgentEntry.ID: CGRect] = [:]

    /// Whether the row ends on the screen.
    func showsEnd(of id: AgentRow.ID?) -> Bool {
        guard let row = id.flatMap({ rows[$0] }) else { return false }
        return row.frame.maxY > 0 && row.frame.maxY <= size.height
    }

    /// The line to keep in its place as the feed's rows change from `old` to `new`, and the point at which it meets the
    /// screen: as far down the line as down the screen, and as far across, as fractions of their sizes.
    /// `ScrollPosition(id:anchor:)` puts the line there. Nil when no line on the screen stays.
    func lineToKeep(
        from old: [AgentRow], to new: [AgentRow], expanded: Set<String>
    ) -> (line: Line, anchor: UnitPoint)? {
        var frames = rows.mapValues(\.frame)
        // A first row that changes gets steps above those it has, which are the lines then.
        let changes = old.first?.id == new.first?.id && old.first != new.first
        if changes, let row = old.first.flatMap({ rows[$0.id]?.frame }) {
            frames.merge(steps.mapValues { $0.offsetBy(dx: row.minX, dy: row.minY) }) { row, _ in row }
        }
        func lines(_ rows: [AgentRow]) -> [Line] {
            rows.enumerated().flatMap { index, row in
                changes && index == 0 ? Self.steps(of: row, expanded: expanded) : [Line(id: row.id)]
            }
        }
        func lineUnder(_ lines: [Line]) -> [String: String] {
            Dictionary(zip(lines.map(\.id), lines.dropFirst().map(\.id)), uniquingKeysWith: { first, _ in first })
        }
        let newLines = lines(new)
        let under = lineUnder(newLines), wasUnder = lineUnder(lines(old))
        return newLines
            .compactMap { line -> (line: Line, frame: CGRect, order: (Int, Int, CGFloat))? in
                guard let frame = frames[line.id], frame.maxY > 0, frame.minY < size.height,
                      frame.height != size.height
                else { return nil }
                // Cards can go in under the last step. What is under them then moves if that step is kept.
                let parts = under[line.id] != wasUnder[line.id]
                // The point of a line about as high as the screen is far off, where little changes count for much.
                let isUnsteady = abs(frame.height - size.height) < 20
                // The feed moves once more as SwiftUI lays out what is above the line. At the top of the screen,
                // nothing is.
                return (line, frame, (parts ? 1 : 0, isUnsteady ? 1 : 0, frame.minY))
            }
            .min { $0.order < $1.order }
            .map { line, frame, _ in
                // Across too: from another point, the feed would move sideways, though it does not scroll that way.
                let across = size.width - frame.width
                let x = across == 0 ? 0 : frame.minX / across
                return (line, UnitPoint(x: x, y: frame.minY / (size.height - frame.height)))
            }
    }

    /// The steps that show in a row, from the top down: those of open work, and the calls of its open groups.
    private static func steps(of row: AgentRow, expanded: Set<String>) -> [Line] {
        guard case .work(let section) = row, section.isOpen(in: expanded) else { return [] }
        return section.entries.flatMap { entry -> [Line] in
            let step = Line(id: entry.id, layout: section.id)
            guard case .toolGroup(let group) = entry, expanded.contains(group.disclosureId(in: expanded)) else {
                return [step]
            }
            return [step] + group.entries.map { Line(id: $0.id, layout: group.id) }
        }
    }
}

extension EnvironmentValues {
    /// Where the steps of the feed's first row tell their places; nil in the other rows.
    @Entry fileprivate var stepPlaces: TranscriptPlace?
    /// The layout that holds the step which tells the feed's position, while one does.
    @Entry fileprivate var positionLayout: String?
}

extension View {
    /// Has the steps in this row of the feed tell their places, if there is something to tell them to.
    func tellsStepPlaces(to place: TranscriptPlace?) -> some View {
        environment(\.stepPlaces, place)
            .coordinateSpace(.named(StepPlace.row))
    }

    /// Lets the steps in the layout with this ID tell the feed's position.
    func positionedByStep(in layout: String?) -> some View {
        environment(\.positionLayout, layout)
    }

    /// Tells the place of a step in its row.
    func stepPlace(_ id: AgentEntry.ID) -> some View {
        modifier(StepPlace(id: id))
    }

    /// Lets a step in this layout tell the feed's position.
    func stepLayout(_ id: String) -> some View {
        modifier(StepLayout(id: id))
    }
}

private struct StepPlace: ViewModifier {
    nonisolated static let row = "row of the feed"
    let id: AgentEntry.ID
    @Environment(\.stepPlaces) private var places

    func body(content: Content) -> some View {
        // Behind the step, which stays the same view whether it tells its place or not.
        content.background {
            if let places {
                Color.clear
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Self.row)) } action: {
                        places.steps[id] = $0
                    }
                    .onDisappear { places.steps[id] = nil }
            }
        }
    }
}

private struct StepLayout: ViewModifier {
    let id: String
    @Environment(\.positionLayout) private var positionLayout

    func body(content: Content) -> some View {
        content.scrollTargetLayout(isEnabled: positionLayout == id)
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
