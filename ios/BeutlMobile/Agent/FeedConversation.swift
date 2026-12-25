import Foundation

/// The conversation as the feed shows it: as it is loaded, but earlier activity goes in when the feed can take it, in
/// up to two stages.
///
/// A page of history can begin inside a turn. The page before it then holds more of that turn, whose row grows with it,
/// and turns to put above. SwiftUI can keep the text being read in its place for either of them, but not for both in
/// one update, after which the feed can even be blank. So the rest of the turn goes in first.
struct FeedConversation: Equatable {
    var rows: [AgentRow] = []
    /// What the agent does now, said under the rows.
    var liveStatus: AgentActivity?
    /// Whether "Load earlier activity" is over the rows.
    var hasEarlier = false
    /// Where the rows begin in the thread's stored events. Nil while no page of history is held.
    var start: Int?

    /// Whether `loaded` begins with earlier activity that does not show yet.
    func isBehind(_ loaded: FeedConversation) -> Bool {
        !rows.isEmpty && !loaded.rows.isEmpty && loaded.start != nil && loaded.start != start
    }

    /// The rows of `loaded` from the first one that shows on. Nil when that one is gone.
    private func rowsFromFirst(of loaded: FeedConversation) -> ArraySlice<AgentRow>? {
        loaded.rows.firstIndex { $0.id == rows.first?.id }.map { loaded.rows[$0...] }
    }

    /// Whether earlier activity goes on inside the first row, the work of its turn, now that this one is `row`.
    private func goesOnInFirst(_ row: AgentRow?) -> Bool {
        guard case .work = rows.first else { return false }
        return row != rows.first
    }

    /// This with what came in after it, while the earlier activity of `loaded` waits. When that goes on inside the
    /// first row, everything waits.
    func withLater(of loaded: FeedConversation) -> FeedConversation {
        guard let rest = rowsFromFirst(of: loaded), !goesOnInFirst(rest.first) else { return self }
        var next = self
        next.rows = Array(rest)
        next.liveStatus = loaded.liveStatus
        return next
    }

    /// The next stage on the way to `loaded`: the earlier activity inside the first row, or the rows above it. In the
    /// latter the others stay as they are laid out, so that their places are true.
    func next(to loaded: FeedConversation) -> FeedConversation {
        var next = loaded
        guard let rest = rowsFromFirst(of: loaded) else { return next }
        if !goesOnInFirst(rest.first) {
            next.rows = loaded.rows[..<rest.startIndex] + rows
            next.liveStatus = liveStatus
        } else if rest.startIndex > 0 {
            next.rows = Array(rest)
            next.hasEarlier = hasEarlier
            next.start = start
        }
        return next
    }
}
