import Foundation

/// The events of one turn of a thread, oldest first.
struct AgentTurn: Identifiable, Equatable, Sendable {
    /// The turn's ID, or nil for events at the start of a page that belong to the turn before it (or to no turn,
    /// at the very start of a thread).
    var turnId: String?
    var events: [RemoteTimelineEntry]

    var id: String { turnId ?? AgentTurn.headId }

    static let headId = "~head"
}

/// The turns of a thread the phone holds: pages of history and the live events after them.
///
/// It follows the desktop's rules (b-editor/beutl `docs/remote-control/README.md`, "Threads"): a turn is the unit the
/// phone replaces, events without a turn ID belong to the turn before them, a history page may start inside a turn,
/// the first live event of a subscription replaces the latest turn, and a rewind takes a turn and every later one.
struct AgentTranscript: Equatable, Sendable {
    private(set) var turns: [AgentTurn] = []
    /// The position of the first held event in the stored history: `before` for the page before it. Nil until a
    /// page of history is held.
    private(set) var historyStart: Int?
    /// Whether stored events come before the first held one.
    private(set) var hasEarlier = false
    /// Turns held from their first event: those a subscription's `replace` delivered. A page before them can still
    /// hold their start, which is not joined on again.
    private(set) var wholeTurns: Set<String> = []
    /// Whether a page of history is held, so ``hasEarlier`` means something.
    var hasHistory: Bool { historyStart != nil }

    /// Groups events into turns as the desktop does: an event with a turn ID starts a new turn when the ID changes;
    /// one without stays with the turn before it. Events before the first turn ID form a turn without an ID.
    static func group(_ entries: [RemoteTimelineEntry]) -> [AgentTurn] {
        var turns: [AgentTurn] = []
        for entry in entries {
            let turnId = entry.event.turnId
            if let last = turns.last, turnId == nil || turnId == last.turnId {
                turns[turns.count - 1].events.append(entry)
            } else {
                turns.append(AgentTurn(turnId: turnId, events: [entry]))
            }
        }
        return turns
    }

    // MARK: History

    /// Puts a page from before the first held event in front of the held turns. A turn the page ends inside of, or
    /// events at the start of the held turns that belong to the page's last turn, are joined into one turn.
    ///
    /// Returns whether the page added events. A page that holds only the start of a turn held whole, as a long turn
    /// the subscription replaced spans several pages, adds none, though it still moves ``historyStart`` back.
    @discardableResult
    mutating func prepend(_ page: RemoteThreadHistory) -> Bool {
        var older = Self.group(page.events)
        if let first = turns.first, let last = older.last {
            if let id = first.turnId, id == last.turnId, wholeTurns.contains(id) {
                older.removeLast()
            } else if first.turnId == nil || first.turnId == last.turnId {
                older[older.count - 1].events += first.events
                turns.removeFirst()
            }
        }
        let added = older.contains { !$0.events.isEmpty }
        turns = older + turns
        historyStart = page.start
        hasEarlier = page.hasMore
        return added
    }

    /// Merges the newest pages of history, fetched after a subscription started (on opening a thread, or again after
    /// `resumed: false`), oldest page first.
    ///
    /// - Turns the pages share with the held ones replace them by ID, except those in `live`: turns the subscription
    ///   has replaced or added to since it started, which are newer than any page.
    /// - Held turns older than the pages stay, when the pages reach a held turn. Pages that reach none, or that come
    ///   after a rewind, replace everything held but the `live` turns.
    mutating func merge(newest pages: [RemoteThreadHistory], live: Set<String>) {
        guard let oldest = pages.first else { return }
        var fresh = Self.group(pages.flatMap(\.events))
        let held = Dictionary(turns.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })

        // The pages' first turn can be cut at its start; a held turn after it is whole, so begin there.
        var prefix: [AgentTurn] = []
        var reachesHeld = false
        // Turns the subscription replaced are newer than the pages; only a turn held from before anchors them.
        if hasHistory, let known = fresh.indices.dropFirst().first(where: {
            fresh[$0].turnId.map { held[$0] != nil && !live.contains($0) } ?? false
        }),
           let heldIndex = turns.firstIndex(where: { $0.turnId == fresh[known].turnId })
        {
            fresh.removeFirst(known)
            prefix = Array(turns[..<heldIndex])
            reachesHeld = true
        }

        let freshIds = Set(fresh.map(\.id))
        fresh = fresh.map { turn in live.contains(turn.id) ? held[turn.id] ?? turn : turn }
        let newerLive = turns.filter { live.contains($0.id) && !freshIds.contains($0.id) }
        prefix.removeAll { freshIds.contains($0.id) || live.contains($0.id) }

        turns = prefix + fresh + newerLive
        if !reachesHeld {
            historyStart = oldest.start
            hasEarlier = oldest.hasMore
        }
    }

    // MARK: Live events

    /// Applies a `threads/event` notification and returns the IDs of the turns it touched.
    @discardableResult
    mutating func apply(_ batch: RemoteThreadEvents) -> Set<String> {
        if batch.replace == true {
            // The latest turn as stored so far. A thread without turns has nothing to replace.
            let replacement = Self.group(batch.events)
            guard let turnId = batch.turnId ?? replacement.first?.turnId else {
                return append(batch.events)
            }
            let turn = AgentTurn(turnId: turnId, events: batch.events)
            wholeTurns.insert(turnId)
            if let index = turns.firstIndex(where: { $0.turnId == turnId }) {
                turns[index] = turn
            } else {
                turns.append(turn)
            }
            return [turnId]
        }
        return append(batch.events)
    }

    /// Drops the turn the desktop went back to and every later one (`threads/rewound`). A turn that is not held comes
    /// before all that are, so none of them stays.
    ///
    /// The desktop stores the turns before it anew, and their positions can move. So no page of history is held any
    /// more: the next pages take the place of what is left. Whether something comes before that does not change.
    mutating func rewind(to turnId: String) {
        turns.removeSubrange((turns.firstIndex { $0.turnId == turnId } ?? 0)...)
        wholeTurns.formIntersection(turns.compactMap(\.turnId))
        historyStart = nil
        if turns.isEmpty { hasEarlier = false }
    }

    private mutating func append(_ entries: [RemoteTimelineEntry]) -> Set<String> {
        var touched = Set<String>()
        for entry in entries {
            if let turnId = entry.event.turnId {
                if let index = turns.lastIndex(where: { $0.turnId == turnId }) {
                    turns[index].events.append(entry)
                } else {
                    turns.append(AgentTurn(turnId: turnId, events: [entry]))
                }
                touched.insert(turnId)
            } else if !turns.isEmpty {
                turns[turns.count - 1].events.append(entry)
                touched.insert(turns[turns.count - 1].id)
            } else {
                turns.append(AgentTurn(turnId: nil, events: [entry]))
                touched.insert(AgentTurn.headId)
            }
        }
        return touched
    }
}
