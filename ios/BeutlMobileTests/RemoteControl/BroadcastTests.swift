import Foundation
import Testing
@testable import BeutlMobile

/// ``Broadcast`` with subscribers that come and go while values go out.
@Suite(.timeLimit(.minutes(1)))
struct BroadcastTests {
    @Test func givesEachSubscriberTheLatestValueAndThoseAfterIt() async {
        let broadcast = Broadcast(initial: 1)
        var early = broadcast.subscribe().makeAsyncIterator()
        broadcast.yield(2)
        var late = broadcast.subscribe().makeAsyncIterator()
        broadcast.yield(3)
        broadcast.finish()
        #expect(await [early.next(), early.next(), early.next(), early.next()] == [1, 2, 3, nil])
        #expect(await [late.next(), late.next(), late.next()] == [2, 3, nil])
    }

    /// Cancelling a task that waits for a value and waking it with one take the same two locks. Taken in opposite orders,
    /// they stop both threads for good, such as the main one as a screen closes.
    @Test func aValueCanGoOutWhileASubscriberIsCancelled() async {
        let broadcast = Broadcast<Int>(replaysLatest: false)
        for _ in 0..<3000 {
            let stream = broadcast.subscribe()
            let reader = Task { for await _ in stream {} }
            await withTaskGroup(of: Void.self) { group in
                group.addTask { broadcast.yield(1) }
                group.addTask { reader.cancel() }
            }
        }
    }
}
