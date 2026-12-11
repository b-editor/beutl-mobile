import Foundation

/// Where the agent screen's data comes from: the desktop's `projects/open` and `threads/*` methods
/// (b-editor/beutl `docs/remote-control/README.md`, "Threads").
///
/// ``RemoteAgentSource`` implements it over a desktop's connection; ``FakeAgentSource`` holds made-up threads for
/// previews, screenshots and tests.
protocol AgentSource: Sendable {
    /// `projects/open`: loads the project on the desktop (in the background) and returns its threads.
    func openProject(id: String) async throws -> RemoteProjectOpened

    /// `projects/close`: this phone no longer holds the project open.
    func closeProject(id: String) async

    /// `threads/list`: the project's threads that are not archived.
    func listThreads(projectId: String) async throws -> [RemoteThreadSummary]

    /// `threads/history`: a page of stored events, oldest first, ending before the position `before` (the newest
    /// page when nil).
    func history(projectId: String, threadId: String, before: Int?, maxTurns: Int?) async throws
        -> RemoteThreadHistory

    /// `threads/subscribe` and the thread's `threads/event` notifications, until the stream is dropped, which
    /// unsubscribes. After the desktop starts a new session in place of the earlier one, the source subscribes again
    /// and sends ``AgentThreadUpdate/resync`` first, so the screen fetches the history it missed.
    func subscribe(projectId: String, threadId: String) async -> AsyncStream<AgentThreadUpdate>

    /// `threads/toolOutput`: a tool call's whole input and outputs.
    func toolOutput(projectId: String, threadId: String, toolCallId: String) async throws -> RemoteToolOutput

    /// Fires when the project's threads may have changed: `projects/changed` named the project (a thread was added,
    /// read, or a turn started or ended) or the desktop started a new session.
    func threadListChanges(projectId: String) async -> AsyncStream<Void>

    /// What the phone can do in a thread: send, approve, answer and stop.
    var commands: any AgentCommands { get }
}

/// What a thread subscription delivers, in order.
enum AgentThreadUpdate: Sendable, Equatable {
    /// The answer to `threads/subscribe`. Its events may have arrived before it.
    case subscribed(RemoteThreadSubscribed)
    /// A `threads/event` notification for the thread.
    case events(RemoteThreadEvents)
    /// The desktop started a new session and forgot this phone's subscription; the source has subscribed again.
    /// Fetch the history again and replace the turns it returns.
    case resync
    /// `threads/subscribe` failed, such as for a thread that is gone.
    case failed(String)
}

/// The actions a phone takes in a thread: send a message, answer a permission or a question, stop a turn.
///
/// The desktop's side of these is b-editor/beutl#5540, which is not merged yet. Until then the app uses
/// ``UnavailableAgentCommands``: the cards and the composer are shown, disabled, with a note. Wire the methods
/// here when #5540 lands; the screens already call them.
protocol AgentCommands: Sendable {
    /// Whether the desktop takes these actions from the phone.
    var isAvailable: Bool { get }

    func send(projectId: String, threadId: String, text: String) async throws
    func resolvePermission(projectId: String, threadId: String, requestId: String, decision: String) async throws
    func answer(projectId: String, threadId: String, requestId: String, answers: [String: [String]]) async throws
    func stop(projectId: String, threadId: String) async throws
}

/// The commands while the desktop cannot take them (until b-editor/beutl#5540).
struct UnavailableAgentCommands: AgentCommands {
    var isAvailable: Bool { false }

    func send(projectId: String, threadId: String, text: String) async throws {
        throw AgentCommandsUnavailableError()
    }

    func resolvePermission(projectId: String, threadId: String, requestId: String, decision: String) async throws {
        throw AgentCommandsUnavailableError()
    }

    func answer(projectId: String, threadId: String, requestId: String, answers: [String: [String]]) async throws {
        throw AgentCommandsUnavailableError()
    }

    func stop(projectId: String, threadId: String) async throws {
        throw AgentCommandsUnavailableError()
    }
}

struct AgentCommandsUnavailableError: LocalizedError, Equatable, Sendable {
    var errorDescription: String? {
        String(localized: "Replying from the phone is not available yet. Answer on the desktop for now.")
    }
}

/// The source while no desktop is chosen: nothing to open.
struct EmptyAgentSource: AgentSource {
    var commands: any AgentCommands { UnavailableAgentCommands() }

    func openProject(id: String) async throws -> RemoteProjectOpened { throw RemoteNotConnectedError() }
    func closeProject(id: String) async {}
    func listThreads(projectId: String) async throws -> [RemoteThreadSummary] { [] }

    func history(projectId: String, threadId: String, before: Int?, maxTurns: Int?) async throws
        -> RemoteThreadHistory
    {
        throw RemoteNotConnectedError()
    }

    func subscribe(projectId: String, threadId: String) async -> AsyncStream<AgentThreadUpdate> {
        AsyncStream { $0.finish() }
    }

    func toolOutput(projectId: String, threadId: String, toolCallId: String) async throws -> RemoteToolOutput {
        throw RemoteNotConnectedError()
    }

    func threadListChanges(projectId: String) async -> AsyncStream<Void> {
        AsyncStream { $0.finish() }
    }
}
