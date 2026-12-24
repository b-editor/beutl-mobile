import Foundation
import Synchronization

/// An unbounded queue with one consumer. `next()` returns nil once the queue is finished and drained, or when the
/// waiting task is cancelled.
final class AsyncQueue<Element: Sendable>: Sendable {
    private struct State {
        var buffer: [Element] = []
        var head = 0
        var finished = false
        var waiter: (id: UInt64, continuation: CheckedContinuation<Element?, Never>)?
        var nextWaiter: UInt64 = 0
    }

    private let state = Mutex(State())

    init() {}

    var isFinished: Bool { state.withLock { $0.finished } }

    /// Returns false when the queue is finished.
    @discardableResult
    func push(_ element: Element) -> Bool {
        let waiter: CheckedContinuation<Element?, Never>? = state.withLock { state in
            guard !state.finished else { return nil }
            if let waiter = state.waiter {
                state.waiter = nil
                return waiter.continuation
            }
            state.buffer.append(element)
            return nil
        }
        if let waiter {
            waiter.resume(returning: element)
            return true
        }
        return !isFinished
    }

    /// Ends the queue. What is already queued is still delivered.
    func finish() {
        let waiter = state.withLock { state -> CheckedContinuation<Element?, Never>? in
            state.finished = true
            defer { state.waiter = nil }
            return state.waiter?.continuation
        }
        waiter?.resume(returning: nil)
    }

    func next() async -> Element? {
        let id = state.withLock { state -> UInt64 in
            state.nextWaiter += 1
            return state.nextWaiter
        }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Element?, Never>) in
                let immediate: Element?? = state.withLock { state in
                    if state.head < state.buffer.count {
                        let element = state.buffer[state.head]
                        state.head += 1
                        if state.head > 64, state.head * 2 > state.buffer.count {
                            state.buffer.removeFirst(state.head)
                            state.head = 0
                        }
                        return .some(element)
                    }
                    if state.finished || Task.isCancelled { return .some(nil) }
                    precondition(state.waiter == nil, "AsyncQueue has one consumer.")
                    state.waiter = (id, continuation)
                    return .none
                }
                if let immediate { continuation.resume(returning: immediate) }
            }
        } onCancel: {
            let waiter = state.withLock { state -> CheckedContinuation<Element?, Never>? in
                guard let waiter = state.waiter, waiter.id == id else { return nil }
                state.waiter = nil
                return waiter.continuation
            }
            waiter?.resume(returning: nil)
        }
    }
}

/// Hands each value to every current subscriber. A subscriber first gets the latest value, when there is one.
final class Broadcast<Element: Sendable>: Sendable {
    private struct State {
        var latest: Element?
        var subscribers: [UUID: AsyncStream<Element>.Continuation] = [:]
        var finished = false
    }

    private let state: Mutex<State>
    private let replaysLatest: Bool

    init(initial: Element? = nil, replaysLatest: Bool = true) {
        state = Mutex(State(latest: initial))
        self.replaysLatest = replaysLatest
    }

    var latest: Element? { state.withLock { $0.latest } }

    func subscribe() -> AsyncStream<Element> {
        let (stream, continuation) = AsyncStream<Element>.makeStream()
        let id = UUID()
        state.withLock { state in
            if replaysLatest, let latest = state.latest { continuation.yield(latest) }
            if state.finished {
                continuation.finish()
            } else {
                state.subscribers[id] = continuation
            }
        }
        continuation.onTermination = { [weak self] _ in
            _ = self?.state.withLock { $0.subscribers.removeValue(forKey: id) }
        }
        return stream
    }

    func yield(_ element: Element) {
        // Outside the lock: waking a subscriber takes its task's lock, which cancelling that task holds while the
        // subscription ends, and that takes this lock.
        let subscribers = state.withLock { state in
            state.latest = element
            return Array(state.subscribers.values)
        }
        for continuation in subscribers { continuation.yield(element) }
    }

    func finish() {
        let subscribers = state.withLock { state in
            state.finished = true
            defer { state.subscribers = [:] }
            return Array(state.subscribers.values)
        }
        for continuation in subscribers { continuation.finish() }
    }
}
