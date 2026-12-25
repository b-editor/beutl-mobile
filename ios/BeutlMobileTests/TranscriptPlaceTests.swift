import SwiftUI
import Testing
import UIKit
@testable import BeutlMobile

/// One at a time: each shows a conversation in a window of its own.
@MainActor
@Suite(.serialized)
struct TranscriptPlaceTests {
    /// Rows from `top` to `bottom` on a screen of 400 × 600 pt.
    private func place(_ rows: [String: (top: CGFloat, bottom: CGFloat)]) -> TranscriptPlace {
        let place = TranscriptPlace()
        place.size = CGSize(width: 400, height: 600)
        place.rows = rows.mapValues {
            .init(frame: CGRect(x: 18, y: $0.top, width: 364, height: $0.bottom - $0.top))
        }
        return place
    }

    private static func row(_ id: String) -> AgentRow { .divider(.init(id: id, kind: .compacted, text: "")) }

    private static func tool(_ id: String) -> AgentEntry {
        .tool(AgentToolCall(id: id, toolCallId: id, name: id, status: .completed))
    }

    private static func work(_ entries: [AgentEntry]) -> AgentRow {
        .work(.init(id: "work", startedAt: nil, duration: 1, entries: entries))
    }

    @Test(arguments: [(100.0, 200.0, 0.2), (-50, 50, -0.1), (-300, 900, 0.5), (0, 200, 0), (400, 600, 1)])
    func aRowMeetsTheScreenAsFarDownAsTheScreenIs(top: CGFloat, bottom: CGFloat, point: CGFloat) throws {
        let row = Self.row("a")
        let kept = try #require(place(["a": (top, bottom)]).lineToKeep(from: [row], to: [row], expanded: []))
        #expect(kept.line == .init(id: "a"))
        #expect(abs(kept.anchor.y - point) < 0.001)
        #expect(abs(top + kept.anchor.y * (bottom - top) - kept.anchor.y * 600) < 0.001)
        #expect(abs(18 + kept.anchor.x * 364 - kept.anchor.x * 400) < 0.001)
    }

    @Test func theRowAtTheTopOfTheScreenIsKept() {
        func kept(_ rows: KeyValuePairs<String, (top: CGFloat, bottom: CGFloat)>) -> String? {
            let feed = rows.map { Self.row($0.key) }
            return place(Dictionary(uniqueKeysWithValues: rows.map { ($0.key, $0.value) }))
                .lineToKeep(from: feed, to: [Self.row("earlier")] + feed, expanded: [])?.line.id
        }
        #expect(kept(["above": (-300, 0), "first": (-80, 250), "second": (250, 350)]) == "first")
        // A row about as high as the screen meets it at a point too far off.
        #expect(kept(["high": (-5, 605), "low": (605, 640)]) == "high")
        #expect(kept(["high": (-315, 290), "low": (290, 640)]) == "low")
        // The rows next to the screen are not on it, and one as high as the screen has no such point.
        #expect(kept(["above": (-300, 0), "all": (0, 600), "below": (600, 640)]) == nil)
    }

    @Test func aStepIsKeptWhereEarlierOnesGoInAboveIt() throws {
        let place = place(["work": (-40, 260), "card": (260, 400), "reply": (400, 500)])
        place.steps = [
            "b": CGRect(x: 0, y: 50, width: 364, height: 34), "group/c": CGRect(x: 0, y: 86, width: 364, height: 104),
            "c": CGRect(x: 0, y: 120, width: 364, height: 34), "d": CGRect(x: 0, y: 156, width: 364, height: 34),
        ]
        let rest = [Self.row("card"), Self.row("reply")]
        let old = [Self.work([Self.tool("b"), .toolGroup(.init(entries: [Self.tool("c"), Self.tool("d")]))])] + rest
        let earlier = Self.work([
            Self.tool("a"), Self.tool("b"), .toolGroup(.init(entries: [Self.tool("c"), Self.tool("d")])),
        ])
        // The step at the top of the screen, 10 pt down.
        let step = try #require(place.lineToKeep(from: old, to: [earlier] + rest, expanded: ["work"]))
        #expect(step.line == .init(id: "b", layout: "work"))
        #expect(abs(step.anchor.y - 10 / (600.0 - 34)) < 0.001)
        #expect(abs(step.anchor.x - 0.5) < 0.001)

        // An open group's header gets calls under it. The first call, 80 pt down, keeps what is under it.
        let joined = Self.work([.toolGroup(.init(entries: ["b", "c", "d"].map(Self.tool)))])
        let call = try #require(place.lineToKeep(from: old, to: [joined] + rest, expanded: ["work", "group/c"]))
        #expect(call.line == .init(id: "c", layout: "group/b"))
        #expect(abs(call.anchor.y - 80 / (600.0 - 34)) < 0.001)

        // Folded, the work has no step to keep. Nor is one kept that a card goes in under, if something under the card
        // can be.
        #expect(place.lineToKeep(from: old, to: [earlier] + rest, expanded: [])?.line == .init(id: "card"))
        let short = [Self.work([Self.tool("b")])] + rest
        let carded = [Self.work([Self.tool("a"), Self.tool("b")]), Self.row("new card")] + rest
        #expect(place.lineToKeep(from: short, to: carded, expanded: ["work"])?.line == .init(id: "card"))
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
        return source(events, isRunning: true)
    }

    private func source(_ events: [AgentTimelineEvent], isRunning: Bool = false) -> FakeAgentSource {
        let summary = RemoteThreadSummary(
            id: "th", title: "T", provider: "claude", isPinned: false, isArchived: false, isUnread: false,
            state: .idle, updatedAt: Self.start.formatted(.iso8601))
        return FakeAgentSource(threads: ["p": [.init(summary: summary, events: events, isRunning: isRunning)]])
    }

    /// Shows the conversation in a window while `body` runs, with its scroll view once it has one.
    private func show(
        _ model: AgentThreadModel, expanded: Set<String> = [], _ body: (UIScrollView) async throws -> Void
    ) async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
        window.rootViewController = UIHostingController(rootView: AgentThreadView(model: model, expanded: expanded))
        window.isHidden = false
        defer { window.isHidden = true }
        await waitUntil("the feed") { feed(in: window) != nil }
        try await body(#require(feed(in: window)))
    }

    private func feed(in view: UIView) -> UIScrollView? {
        // The composer's text field is a scroll view too.
        if let scrollView = view as? UIScrollView, scrollView.contentSize.height > 1000 { return scrollView }
        return view.subviews.lazy.compactMap { feed(in: $0) }.first
    }

    /// Scrolls up as the user does, until the text to read is on the screen.
    private func scrollUp(_ feed: UIScrollView) async throws {
        putFinger(on: feed)
        for _ in 0..<pollBudget where (readText(in: feed) ?? 0) < 130 {
            feed.contentOffset.y = max(feed.contentOffset.y - 40, -feed.adjustedContentInset.top)
            feed.window?.layoutIfNeeded()
            try await Task.sleep(for: .milliseconds(5))
        }
        await frames(5)
        liftFinger(from: feed)
        await frames(5)
    }

    private func frames(_ count: Int) async {
        let screen = ScreenFrames()
        await screen.pass(count)
        screen.stop()
    }

    /// Tells SwiftUI of a finger that moves the feed, which holds until the offset changes.
    private func putFinger(on feed: UIScrollView) {
        feed.delegate?.scrollViewWillBeginDragging?(feed)
    }

    private func liftFinger(from feed: UIScrollView) {
        feed.delegate?.scrollViewDidEndDragging?(feed, willDecelerate: false)
    }

    private func blockMainThread(for seconds: TimeInterval) {
        Thread.sleep(forTimeInterval: seconds)
    }

    /// Where the text to read is on the screen: its layer is the only one as wide.
    private func readText(in feed: UIScrollView) -> CGFloat? {
        lines(200..<280, in: feed.layer, atMost: 1).first.map { $0.convert($0.bounds, to: feed.window?.layer).minY }
    }

    /// The layers in `layer` that hold one line of text as wide as `widths`.
    private func lines(_ widths: Range<CGFloat>, in layer: CALayer, atMost count: Int = .max) -> [CALayer] {
        if widths.contains(layer.bounds.width), layer.bounds.height < 30 { return [layer] }
        var found: [CALayer] = []
        for sublayer in layer.sublayers ?? [] where found.count < count {
            found += lines(widths, in: sublayer, atMost: count - found.count)
        }
        return found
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

    /// What goes on when history comes in.
    enum Moment: CaseIterable {
        case atRest
        /// A finger is on the feed.
        case scrolling
        /// The main thread has much to do, for longer than the feed usually takes to be laid out.
        case busy
    }

    /// Lets the history held back come in, and expects the text to read to stay where it is, which this returns.
    private func letHistoryIn(
        _ source: FakeAgentSource, _ model: AgentThreadModel, _ feed: UIScrollView, _ moment: Moment
    ) async throws -> CGFloat {
        if moment == .scrolling { putFinger(on: feed) }
        let place = try #require(readText(in: feed)), offset = feed.contentOffset.y
        let start = model.transcript.historyStart
        var farthest: CGFloat = 0
        let screen = ScreenFrames { farthest = max(farthest, abs((self.readText(in: feed) ?? .infinity) - place)) }
        defer { screen.stop() }
        await source.releaseHistory()
        await source.holdHistory()
        await waitUntil("the history") { model.transcript.historyStart != start }
        if moment == .busy {
            for _ in 0..<4 {
                blockMainThread(for: 0.15)
                await Task.yield()
            }
        }
        if moment == .scrolling {
            // It waits until the finger is gone.
            try await Task.sleep(for: .milliseconds(100))
            #expect(abs(feed.contentOffset.y - offset) < 1)
            #expect(abs((readText(in: feed) ?? 0) - place) < 1)
            liftFinger(from: feed)
        }
        await waitUntil("what comes before the text") { feed.contentOffset.y > offset + 50 }
        await screen.pass(30)
        #expect(farthest < 1, "on some frame")
        #expect(feed.contentOffset.x == 0)
        return place
    }

    @Test(arguments: Moment.allCases)
    func theTextStaysInItsPlaceWhenEarlierTurnsComeIn(moment: Moment) async throws {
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
                try await places.append(letHistoryIn(source, model, feed, moment))
                #expect(model.transcript.turns.count == turns)
            }
            places.append(readText(in: feed) ?? 0)
            #expect(places.allSatisfy { abs($0 - places[0]) < 1 })
        }
    }

    @Test(arguments: Moment.allCases)
    func theTextStaysInItsPlaceWhenHistoryComesInAfterTheLatestTurn(moment: Moment) async throws {
        let source = source(reading: 24)
        await source.holdHistory()
        let model = AgentThreadModel(projectId: "p", threadId: "th", source: source)
        try await show(model) { feed in
            try await scrollUp(feed)
            let place = try await letHistoryIn(source, model, feed, moment)
            #expect(model.transcript.turns.count == 10)

            // The reply that the text is in grows below it, at once and for a while.
            for _ in 1...10 {
                await writeLine(source)
                try await Task.sleep(for: .milliseconds(40))
            }
            await waitUntil("the lines") { lines(290..<366, in: feed.layer).count >= 10 }
            #expect(abs((readText(in: feed) ?? 0) - place) < 1)
        }
    }

    @Test func theTextStaysInItsPlaceWhenTheUserScrollsAsTheThreadOpens() async throws {
        let source = source(reading: 24)
        await source.holdHistory()
        let model = AgentThreadModel(projectId: "p", threadId: "th", source: source)
        try await show(model) { feed in
            // At once, before the first rows are laid out for good.
            putFinger(on: feed)
            feed.contentOffset.y -= 400
            feed.window?.layoutIfNeeded()
            _ = try await letHistoryIn(source, model, feed, .atRest)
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
                await frames(2)
            }
            liftFinger(from: feed)
            await frames(10)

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

    // MARK: A turn whose earlier steps come in

    /// Where the text to read is, in or under the open work of a turn that the newest page begins inside of.
    enum Reading: CaseIterable {
        case step, callOfAnOpenGroup, stepUnderAGroup, stepUnderThePlan, turnBelow, end
    }

    /// Twenty-one turns, of which the one before the last took sixty steps.
    private func source(_ reading: Reading) -> FakeAgentSource {
        let groups = [.callOfAnOpenGroup, .stepUnderAGroup].contains(reading)
        // At the end, the text is still on the screen.
        let lines = reading == .end ? 14 : 24
        var events: [AgentTimelineEvent] = []
        for number in 1...21 {
            let time = Self.start.addingTimeInterval(Double(number) * 600)
            let turn = FakeTurn(threadId: "th", turnId: "t\(number)", at: time)
            turn.user(number == 21 && [.turnBelow, .end].contains(reading) ? Self.read : "Question \(number)")
            if number == 20 {
                for step in 1...60 {
                    if reading == .stepUnderThePlan, step % 7 == 1 {
                        turn.plan([("One", "completed"), ("Two", "pending")])
                    }
                    let isRead = step == 48 && reading == .callOfAnOpenGroup
                    turn.tool("c\(step)", isRead ? Self.read : "Read", output: isRead ? "" : "ok")
                    // A message between two calls keeps them out of one group.
                    guard !groups || step % 20 == 11 else { continue }
                    let text = [.step, .stepUnderThePlan].contains(reading) && step == 52
                        || reading == .stepUnderAGroup && step == 51
                    turn.message(text ? Self.read : "Step \(step)", id: "m\(step)")
                }
                turn.message("The end", id: "end")
            } else {
                let count = number == 21 ? lines : 1 + number * 11 % 23
                turn.message((1...count).map { "Line \($0)" }.joined(separator: "\n\n"))
            }
            events += turn.completed().events
        }
        return source(events)
    }

    /// Holds back every page of history after the next one.
    private func holdHistoryAfterTheNextPage(_ source: FakeAgentSource) async {
        let count = await source.historyRequests.count
        while await source.historyRequests.count == count { try? await Task.sleep(for: .milliseconds(1)) }
        await source.holdHistory()
    }

    private nonisolated static let readings: [(Reading, Moment)] =
        Reading.allCases.map { ($0, .atRest) } + [(.step, .scrolling), (.step, .busy), (.end, .scrolling)]

    @Test(arguments: readings)
    func theTextStaysInItsPlaceWhenEarlierStepsComeIn(reading: Reading, moment: Moment) async throws {
        let source = source(reading)
        await source.setMaxPageEvents(60)
        let model = AgentThreadModel(projectId: "p", threadId: "th", source: source)
        let holding = Task { await holdHistoryAfterTheNextPage(source) }
        // That begins inside a group, with its 43rd call.
        let open: Set = reading == .callOfAnOpenGroup ? ["work/t20", "group/tool/t20/c43"] : ["work/t20"]
        try await show(model, expanded: open) { feed in
            await waitUntil("the newest page") { model.transcript.turns.count == 2 }
            await holding.value
            if reading == .end {
                try await Task.sleep(for: .milliseconds(200))
            } else {
                try await scrollUp(feed)
            }
            // The next page holds more steps, and the one after it the rest of them and the turns before.
            var places: [CGFloat] = []
            for turns in [2, 11] {
                Task { await model.loadEarlier() }
                await waitUntil("the request") { model.isLoadingEarlier }
                await source.setMaxPageEvents(.max)
                try await places.append(letHistoryIn(source, model, feed, moment))
                #expect(model.transcript.turns.count == turns)
            }
            places.append(readText(in: feed) ?? 0)
            #expect(places.allSatisfy { abs($0 - places[0]) < 1 })
            if reading == .end { #expect(abs(distanceFromEnd(feed)) < 1) }
        }
    }

    @Test func aPageThatComesInWhileAnotherIsLaidOutGoesInToo() async throws {
        let source = source(.step)
        await source.setMaxPageEvents(40)
        let model = AgentThreadModel(projectId: "p", threadId: "th", source: source)
        let holding = Task { await holdHistoryAfterTheNextPage(source) }
        try await show(model, expanded: ["work/t20"]) { feed in
            await waitUntil("the newest page") { model.transcript.turns.count == 2 }
            await holding.value
            try await scrollUp(feed)
            let place = try #require(readText(in: feed)), offset = feed.contentOffset.y

            // Both hold steps of the one turn, ten each.
            Task { await model.loadEarlier() }
            await waitUntil("the request") { model.isLoadingEarlier }
            await source.releaseHistory()
            await waitUntil("the steps of the first") { feed.contentOffset.y > offset + 50 && !model.isLoadingEarlier }
            await model.loadEarlier()
            await waitUntil("the steps of both") { feed.contentOffset.y > offset + 1000 }
            await frames(30)
            #expect(abs((readText(in: feed) ?? 0) - place) < 1)
        }
    }

    @Test func theFeedStartsOverWhenNoneOfItsTurnsStay() async throws {
        let source = source(reading: 12)
        let model = AgentThreadModel(projectId: "p", threadId: "th", source: source)
        try await show(model) { old in
            await waitUntil("the newest page") { model.transcript.turns.count == 10 }
            await frames(20)
            let window = try #require(old.window)
            // A finger is on the feed as that goes, and never leaves it.
            putFinger(on: old)
            await frames(5)
            let holding = Task { await holdHistoryAfterTheNextPage(source) }
            await source.rewind(to: "t13", projectId: "p", threadId: "th")
            await waitUntil("the turns left") { model.transcript.turns.map(\.id) == (3...12).map { "t\($0)" } }
            await waitUntil("the text of the last of them") { self.feed(in: window).flatMap(readText) != nil }
            await holding.value
            await frames(20)

            // The new feed takes in what comes before them.
            let feed = try #require(self.feed(in: window)), height = feed.contentSize.height
            Task { await model.loadEarlier() }
            await waitUntil("the request") { model.isLoadingEarlier }
            await source.releaseHistory()
            await waitUntil("the turns before") { feed.contentSize.height > height + 100 }
        }
    }
}

/// The frames that the screen shows, however busy the Mac is. SwiftUI has seen all that happened before one.
@MainActor
private final class ScreenFrames: NSObject {
    private let look: () -> Void
    private var link: CADisplayLink?
    private var left = 0
    private var passed: CheckedContinuation<Void, Never>?

    /// Looks at each frame until ``stop()``.
    init(look: @escaping () -> Void = {}) {
        self.look = look
        super.init()
        link = CADisplayLink(target: self, selector: #selector(showFrame))
        link?.add(to: .main, forMode: .common)
    }

    func pass(_ count: Int) async {
        left = count
        await withCheckedContinuation { passed = $0 }
    }

    func stop() { link?.invalidate() }

    @objc private func showFrame() {
        look()
        left -= 1
        if left == 0 { passed?.resume() }
    }
}
