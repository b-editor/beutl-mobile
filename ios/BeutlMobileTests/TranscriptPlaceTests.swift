import SwiftUI
import Testing
import UIKit
@testable import BeutlMobile

/// One at a time: each shows a conversation in a window of its own.
@MainActor
@Suite(.serialized)
struct TranscriptPlaceTests {
    /// Rows from `top` to `bottom` on a screen of 600 pt.
    private func place(_ rows: [String: (top: CGFloat, bottom: CGFloat)]) -> TranscriptPlace {
        let place = TranscriptPlace()
        place.height = 600
        place.rows = rows.mapValues {
            .init(frame: CGRect(x: 18, y: $0.top, width: 366, height: $0.bottom - $0.top))
        }
        return place
    }

    @Test(arguments: [(100.0, 200.0, 0.2), (-50, 50, -0.1), (-300, 900, 0.5), (0, 200, 0), (400, 600, 1)])
    func aRowMeetsTheScreenAsFarDownAsTheScreenIs(top: CGFloat, bottom: CGFloat, point: CGFloat) throws {
        let row = try #require(place(["a": (top, bottom)]).rowOnScreen)
        #expect(row.id == "a")
        #expect(abs(row.anchor.y - point) < 0.001)
        #expect(abs(top + row.anchor.y * (bottom - top) - row.anchor.y * 600) < 0.001)
    }

    @Test func theRowThatMeetsTheScreenNearestToItsTopIsTold() {
        // Points 0.5 down, 0.08 and -2.
        #expect(place(["user": (250, 350), "reply": (-80, 1600), "work": (-200, 300)]).rowOnScreen?.id == "reply")
        // The rows next to the screen are not on it, and one as high as the screen has no such point.
        #expect(place(["above": (-300, 0), "all": (0, 600), "below": (600, 640)]).rowOnScreen == nil)
    }

    @Test func aRowShowsItsEndUntilThatLeavesTheScreen() {
        let place = place(["above": (-300, 0), "last": (300, 600), "cut": (500, 601)])
        #expect(place.showsEnd(of: "last"))
        #expect(!place.showsEnd(of: "above"))
        #expect(!place.showsEnd(of: "cut"))
        #expect(!place.showsEnd(of: "not laid out"))
    }

    // MARK: The conversation on a screen of its own

    private static let read = "The text that the reader reads"
    private static let start = Date(timeIntervalSince1970: 1_800_000_000)

    /// A thread of 24 turns with rows of many heights, the last of which runs. The text to read is the message of the
    /// turn `reading`, or in the middle of the long reply that the last one writes. Without it, that reply is short.
    private func source(reading: Int?) -> FakeAgentSource {
        func lines(_ count: Int) -> String { (1...count).map { "Line \($0)" }.joined(separator: "\n\n") }
        var events: [AgentTimelineEvent] = []
        for number in 1...24 {
            let time = Self.start.addingTimeInterval(Double(number) * 60)
            let turn = FakeTurn(threadId: "th", turnId: "t\(number)", at: time)
            turn.user(number == reading && number < 24 ? Self.read : lines(1 + number * 7 % 5))
            if number < 24 {
                turn.message(lines(1 + number * 11 % 23)).completed()
            } else {
                let long = [lines(30), Self.read, lines(30)].joined(separator: "\n\n")
                turn.delta(reading == 24 ? long : lines(2), message: "last")
            }
            events += turn.events
        }
        let summary = RemoteThreadSummary(
            id: "th", title: "T", provider: "claude", isPinned: false, isArchived: false, isUnread: false,
            state: .idle, updatedAt: Self.start.formatted(.iso8601))
        let thread = FakeAgentSource.Thread(summary: summary, events: events, isRunning: true)
        return FakeAgentSource(threads: ["p": [thread]])
    }

    /// Shows the conversation in a window while `body` runs, with its scroll view once it has one.
    private func show(_ model: AgentThreadModel, _ body: (UIScrollView) async throws -> Void) async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
        window.rootViewController = UIHostingController(rootView: AgentThreadView(model: model))
        window.isHidden = false
        defer { window.isHidden = true }
        // The composer's text field is a scroll view too.
        func feed(in view: UIView) -> UIScrollView? {
            if let scrollView = view as? UIScrollView, scrollView.contentSize.height > 1000 { return scrollView }
            return view.subviews.lazy.compactMap { feed(in: $0) }.first
        }
        await waitUntil("the feed") { feed(in: window) != nil }
        try await body(#require(feed(in: window)))
    }

    /// Scrolls up as the user does, until the text to read is on the screen.
    private func scrollUp(_ feed: UIScrollView) async throws {
        putFinger(on: feed)
        for _ in 0..<pollBudget where (readText(in: feed) ?? 0) < 130 {
            feed.contentOffset.y = max(feed.contentOffset.y - 40, -feed.adjustedContentInset.top)
            feed.window?.layoutIfNeeded()
            try await Task.sleep(for: .milliseconds(5))
        }
        liftFinger(from: feed)
        try await Task.sleep(for: .milliseconds(100))
    }

    /// Tells SwiftUI of a finger that moves the feed, which holds until the offset changes.
    private func putFinger(on feed: UIScrollView) {
        feed.delegate?.scrollViewWillBeginDragging?(feed)
    }

    private func liftFinger(from feed: UIScrollView) {
        feed.delegate?.scrollViewDidEndDragging?(feed, willDecelerate: false)
    }

    /// Where the text to read is on the screen: its layer is the only one as wide.
    private func readText(in feed: UIScrollView) -> CGFloat? {
        lines(200..<280, in: feed).first.map { $0.convert($0.bounds, to: feed.window?.layer).minY }
    }

    /// The layers of the feed that hold one line of text as wide as `widths`.
    private func lines(_ widths: Range<CGFloat>, in feed: UIScrollView) -> [CALayer] {
        func layers(_ layer: CALayer) -> [CALayer] { [layer] + (layer.sublayers ?? []).flatMap(layers) }
        return layers(feed.layer).filter { widths.contains($0.bounds.width) && $0.bounds.height < 30 }
    }

    private func distanceFromEnd(_ feed: UIScrollView) -> CGFloat {
        feed.contentSize.height + feed.adjustedContentInset.bottom - feed.bounds.height - feed.contentOffset.y
    }

    private func waitUntil(_ what: Comment, _ condition: () -> Bool) async {
        for _ in 0..<pollBudget where !condition() { try? await Task.sleep(for: .milliseconds(5)) }
        #expect(condition(), what)
    }

    /// The last turn's reply goes on by a line, which is wider than any other text.
    private func writeLine(_ source: FakeAgentSource) async {
        let more = FakeTurn(threadId: "th", turnId: "t24", at: .now)
        more.delta("\n\nWritten while the text above is being read", message: "last")
        await source.send(more.events, projectId: "p", threadId: "th")
    }

    /// Lets the history held back come in, and expects `turns` in the feed and the text to read where it was. Returns
    /// where that is.
    private func letHistoryIn(
        _ source: FakeAgentSource, _ model: AgentThreadModel, _ feed: UIScrollView, turns: Int, whileScrolling: Bool
    ) async throws -> CGFloat {
        if whileScrolling { putFinger(on: feed) }
        let place = try #require(readText(in: feed)), offset = feed.contentOffset.y
        await source.releaseHistory()
        await source.holdHistory()
        await waitUntil("the history") { model.transcript.turns.count == turns }
        if whileScrolling {
            // It waits until the finger is gone.
            try await Task.sleep(for: .milliseconds(100))
            #expect(abs(feed.contentOffset.y - offset) < 1)
            #expect(abs((readText(in: feed) ?? 0) - place) < 1)
            liftFinger(from: feed)
        }
        await waitUntil("the turns above") { feed.contentOffset.y > offset + 100 }
        #expect(abs((readText(in: feed) ?? 0) - place) < 1)
        return place
    }

    @Test(arguments: [false, true])
    func theTextStaysInItsPlaceWhenEarlierTurnsComeIn(whileScrolling: Bool) async throws {
        // The newest page holds three turns, the one before it a short one, and the next ten.
        let source = source(reading: 22)
        await source.setMaxPageEvents(11)
        let model = AgentThreadModel(projectId: "p", threadId: "th", source: source)
        try await show(model) { feed in
            await waitUntil("the newest page") { model.transcript.turns.count == 3 }
            await source.setMaxPageEvents(4)
            await source.holdHistory()
            try await scrollUp(feed)
            // The second page comes in with the feed left as the first one did.
            var places: [CGFloat] = []
            for turns in [4, 14] {
                Task { await model.loadEarlier() }
                await waitUntil("the request") { model.isLoadingEarlier }
                await source.setMaxPageEvents(.max)
                try await places.append(
                    letHistoryIn(source, model, feed, turns: turns, whileScrolling: whileScrolling))
                try await Task.sleep(for: .milliseconds(200))
            }
            places.append(readText(in: feed) ?? 0)
            #expect(places.allSatisfy { abs($0 - places[0]) < 1 })
        }
    }

    @Test(arguments: [false, true])
    func theTextStaysInItsPlaceWhenHistoryComesInAfterTheLatestTurn(whileScrolling: Bool) async throws {
        let source = source(reading: 24)
        await source.holdHistory()
        let model = AgentThreadModel(projectId: "p", threadId: "th", source: source)
        try await show(model) { feed in
            try await scrollUp(feed)
            let place = try await letHistoryIn(source, model, feed, turns: 10, whileScrolling: whileScrolling)

            // The reply that the text is in grows below it, at once and for a while.
            for _ in 1...10 {
                await writeLine(source)
                try await Task.sleep(for: .milliseconds(40))
            }
            await waitUntil("the lines") { lines(290..<366, in: feed).count >= 10 }
            #expect(abs((readText(in: feed) ?? 0) - place) < 1)
        }
    }

    @Test func theFeedStaysOnItsEndWhenEarlierTurnsComeIn() async throws {
        let source = source(reading: 24)
        await source.holdHistory()
        let model = AgentThreadModel(projectId: "p", threadId: "th", source: source)
        try await show(model) { feed in
            // The latest turn is there first, then the newest page, then the one before it.
            for turns in [1, 10, 20] {
                let height = feed.contentSize.height
                if turns == 10 { await source.releaseHistory() }
                if turns == 20 { await model.loadEarlier() }
                await waitUntil("the turns") {
                    model.transcript.turns.count == turns && (turns == 1 || feed.contentSize.height > height + 1000)
                }
                try await Task.sleep(for: .milliseconds(200))
                #expect(abs(distanceFromEnd(feed)) < 1, "with \(turns) turns")
                #expect(feed.contentOffset.x == 0, "with \(turns) turns")
            }
        }
    }

    @Test func theFeedFollowsAnEndTheUserCameBackTo() async throws {
        let source = source(reading: nil)
        let model = AgentThreadModel(projectId: "p", threadId: "th", source: source)
        try await show(model) { feed in
            await waitUntil("the newest page") { model.transcript.turns.count == 10 }
            try await Task.sleep(for: .milliseconds(200))
            putFinger(on: feed)
            for step in [-40.0, -40, 40, 40] {
                feed.contentOffset.y += step
                feed.window?.layoutIfNeeded()
                try await Task.sleep(for: .milliseconds(20))
            }
            liftFinger(from: feed)
            try await Task.sleep(for: .milliseconds(200))

            // Earlier turns come in while the reply goes on. A line may be a moment ahead of the feed.
            Task { await model.loadEarlier() }
            for line in 1...20 {
                await writeLine(source)
                try await Task.sleep(for: .milliseconds(20))
                #expect(distanceFromEnd(feed) < 40, "after line \(line)")
            }
            #expect(model.transcript.turns.count == 20)
        }
    }
}
