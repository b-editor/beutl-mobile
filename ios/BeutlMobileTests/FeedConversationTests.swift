import Testing
@testable import BeutlMobile

struct FeedConversationTests {
    private static func reply(_ id: String, _ text: String = "") -> AgentRow {
        .reply(.init(id: id, text: text, isFinal: true))
    }

    /// The work of a turn, as far as `steps` of it are loaded.
    private static func work(_ steps: ClosedRange<Int>) -> AgentRow {
        .work(.init(id: "work", startedAt: nil, duration: 1, entries: steps.map {
            .message(.init(id: "\($0)", text: "", isFinal: false))
        }))
    }

    @Test func theRestOfATurnGoesInBeforeTheTurnsAboveIt() {
        let shown = FeedConversation(rows: [Self.work(5...6), Self.reply("end")], hasEarlier: true, start: 50)
        let loaded = FeedConversation(
            rows: [Self.reply("above"), Self.work(1...6), Self.reply("card"), Self.reply("end")], start: 10)
        #expect(shown.isBehind(loaded))

        let first = shown.next(to: loaded)
        #expect(first.rows == [Self.work(1...6), Self.reply("card"), Self.reply("end")])
        #expect(first.hasEarlier)
        #expect(first.isBehind(loaded))

        let second = first.next(to: loaded)
        #expect(second.rows == loaded.rows)
        #expect(!second.hasEarlier)
        #expect(second == loaded)
    }

    @Test func aPageInsideTheTurnGoesInAtOnce() {
        let shown = FeedConversation(rows: [Self.work(5...6)], hasEarlier: true, start: 50)
        let loaded = FeedConversation(rows: [Self.work(3...6)], hasEarlier: true, start: 30)
        let next = shown.next(to: loaded)
        #expect(next.rows == loaded.rows)
        #expect(!next.isBehind(loaded))
    }

    @Test func rowsStayAsTheyAreLaidOutWhileOthersGoInAboveThem() {
        let shown = FeedConversation(rows: [Self.reply("a", "It"), Self.reply("b")], liveStatus: .responding, start: 50)
        let loaded = FeedConversation(
            rows: [Self.reply("above"), Self.reply("a", "It goes on"), Self.reply("b"), Self.reply("c")], start: 10)
        let next = shown.next(to: loaded)
        #expect(next.rows == [Self.reply("above"), Self.reply("a", "It"), Self.reply("b")])
        #expect(next.liveStatus == .responding)
        #expect(!next.isBehind(loaded))

        // While they wait, what comes in below them shows.
        let waiting = shown.withLater(of: loaded)
        #expect(waiting.rows == [Self.reply("a", "It goes on"), Self.reply("b"), Self.reply("c")])
        #expect(waiting.liveStatus == nil)
        #expect(waiting.isBehind(loaded))
    }

    @Test func aTurnThatGetsEarlierStepsWaitsAsItIs() {
        let shown = FeedConversation(rows: [Self.work(5...6), Self.reply("end")], start: 50)
        let loaded = FeedConversation(rows: [Self.work(1...6), Self.reply("card"), Self.reply("end")], start: 10)
        #expect(shown.withLater(of: loaded) == shown)
    }

    @Test func onlyEarlierActivityIsWaitedFor() {
        let shown = FeedConversation(rows: [Self.reply("a")], start: 50)
        #expect(!shown.isBehind(FeedConversation(rows: [Self.reply("a"), Self.reply("b")], start: 50)))
        // After a rewind no page of history is held, and there may be nothing left.
        #expect(!shown.isBehind(FeedConversation(rows: [Self.reply("a")])))
        #expect(!shown.isBehind(FeedConversation(start: 0)))
        #expect(!FeedConversation().isBehind(shown))
        // The first row is gone: all of the rest takes its place.
        let other = FeedConversation(rows: [Self.reply("b")], start: 10)
        #expect(shown.next(to: other).rows == other.rows)
        #expect(shown.withLater(of: other) == shown)
    }
}
