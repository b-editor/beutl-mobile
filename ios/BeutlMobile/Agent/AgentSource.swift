import Foundation

/// Where the agent screen's data comes from: the desktop's `projects/open` and `threads/*` methods
/// (b-editor/beutl `docs/remote-control/README.md`, "Threads").
///
/// ``RemoteAgentSource`` implements it over a desktop's connection; ``FakeAgentSource`` holds made-up threads for
/// previews, screenshots and tests. The actions (b-editor/beutl `docs/remote-control/README.md`, "Acting on threads")
/// reach the phone back as the thread's own events.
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

    // MARK: Acting on threads (`threads.write`)

    /// `agents/providers`: the agent providers set up on the desktop, with their models.
    func providers() async throws -> RemoteAgentProviders

    /// `threads/create`: a new thread of the project; returns its ID. Nil chooses the desktop's default.
    func createThread(projectId: String, providerId: String, model: String?, reasoningEffort: String?) async throws
        -> String

    /// `threads/send`: runs a turn with the message, or queues it behind the running turn.
    func send(projectId: String, threadId: String, text: String, frame: RemoteFrameAttachment?) async throws
        -> RemoteThreadSent

    /// `threads/send` with project material files attached (`threads.files`).
    func send(projectId: String, threadId: String, text: String, frame: RemoteFrameAttachment?,
              files: [RemoteThreadFileAttachment]?) async throws -> RemoteThreadSent

    /// `files/upload*` and `materials/import`: copy a photo or video from the phone into the project's materials.
    func importMaterial(projectId: String, fileURL: URL, name: String?) async throws -> RemoteMaterial

    /// `exports/start`: export a scene of the project on the desktop.
    func startExport(projectId: String, scene: String?) async throws -> RemoteExport

    /// `exports/status`.
    func exportStatus(exportId: String) async throws -> RemoteExport

    /// `exports/cancel`.
    func cancelExport(exportId: String) async throws -> RemoteExport

    /// `exports/changed` notifications while the screen lives.
    func exportChanges() async -> AsyncStream<RemoteExport>

    /// `files/downloadBegin` and the transfer: download a completed export to a phone file.
    func downloadExport(offerId: String, to destination: URL) async throws -> URL

    /// `threads/respondPermission`: answers a permission request. `-32018` once it was answered elsewhere.
    func respondPermission(projectId: String, threadId: String, requestId: String,
                           decision: RemotePermissionDecision) async throws

    /// `threads/answerQuestion`: answers a question request, by question ID. `-32018` once it was answered elsewhere.
    func answerQuestion(projectId: String, threadId: String, requestId: String, answers: [String: [String]])
        async throws

    /// `threads/cancelTurn`: stops the running turn, as the Agent tab's Stop button does.
    func cancelTurn(projectId: String, threadId: String) async throws

    /// `threads/respondSurface`: records a choice or form result on a Generative UI card, with its optional prompt or
    /// safe `beutl://` link (`threads.surface`).
    func respondSurface(projectId: String, threadId: String, answer: AgentSurfaceAnswer) async throws
}

extension AgentSource {
    /// Older sources and test fakes only need the original `threads/send`; a real desktop implements the file overload.
    func send(projectId: String, threadId: String, text: String, frame: RemoteFrameAttachment?,
              files: [RemoteThreadFileAttachment]?) async throws -> RemoteThreadSent {
        if files?.isEmpty ?? true {
            return try await send(projectId: projectId, threadId: threadId, text: text, frame: frame)
        }
        throw RemoteThreadActionsUnsupportedError()
    }

    func importMaterial(projectId: String, fileURL: URL, name: String?) async throws -> RemoteMaterial {
        throw RemoteThreadActionsUnsupportedError()
    }

    func startExport(projectId: String, scene: String?) async throws -> RemoteExport {
        throw RemoteThreadActionsUnsupportedError()
    }

    func exportStatus(exportId: String) async throws -> RemoteExport {
        throw RemoteThreadActionsUnsupportedError()
    }

    func cancelExport(exportId: String) async throws -> RemoteExport {
        throw RemoteThreadActionsUnsupportedError()
    }

    func exportChanges() async -> AsyncStream<RemoteExport> {
        AsyncStream { $0.finish() }
    }

    func downloadExport(offerId: String, to destination: URL) async throws -> URL {
        throw RemoteThreadActionsUnsupportedError()
    }
}

/// A response to a Generative UI card: what to record (an option or a form result) and what the card's action runs.
struct AgentSurfaceAnswer: Equatable, Sendable {
    var toolCallId: String
    var surfaceId: String
    var surfaceTurnId: String?
    var optionId: String?
    var formValues: JSONValue?
    var formSkipped: Bool?
    var prompt: String?
    var navigateUri: String?
}

/// What a thread subscription delivers, in order.
enum AgentThreadUpdate: Sendable, Equatable {
    /// The answer to `threads/subscribe`. Its events may have arrived before it.
    case subscribed(RemoteThreadSubscribed)
    /// A `threads/event` notification for the thread.
    case events(RemoteThreadEvents)
    /// `threads/rewound`: the desktop went back to before a turn. It is gone, with every later one.
    case rewound(RemoteThreadRewound)
    /// The desktop started a new session and forgot this phone's subscription; the source has subscribed again.
    /// Fetch the history again and replace the turns it returns.
    case resync
    /// `threads/subscribe` failed, such as for a thread that is gone.
    case failed(String)
}

/// The source while no desktop is chosen: nothing to open.
struct EmptyAgentSource: AgentSource {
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

    func providers() async throws -> RemoteAgentProviders { throw RemoteNotConnectedError() }

    func createThread(projectId: String, providerId: String, model: String?, reasoningEffort: String?) async throws
        -> String
    {
        throw RemoteNotConnectedError()
    }

    func send(projectId: String, threadId: String, text: String, frame: RemoteFrameAttachment?) async throws
        -> RemoteThreadSent
    {
        throw RemoteNotConnectedError()
    }

    func send(projectId: String, threadId: String, text: String, frame: RemoteFrameAttachment?,
              files: [RemoteThreadFileAttachment]?) async throws -> RemoteThreadSent {
        throw RemoteNotConnectedError()
    }

    func importMaterial(projectId: String, fileURL: URL, name: String?) async throws -> RemoteMaterial {
        throw RemoteNotConnectedError()
    }

    func startExport(projectId: String, scene: String?) async throws -> RemoteExport { throw RemoteNotConnectedError() }
    func exportStatus(exportId: String) async throws -> RemoteExport { throw RemoteNotConnectedError() }
    func cancelExport(exportId: String) async throws -> RemoteExport { throw RemoteNotConnectedError() }

    func exportChanges() async -> AsyncStream<RemoteExport> {
        AsyncStream { $0.finish() }
    }

    func downloadExport(offerId: String, to destination: URL) async throws -> URL {
        throw RemoteNotConnectedError()
    }

    func respondPermission(projectId: String, threadId: String, requestId: String,
                           decision: RemotePermissionDecision) async throws
    {
        throw RemoteNotConnectedError()
    }

    func answerQuestion(projectId: String, threadId: String, requestId: String, answers: [String: [String]])
        async throws
    {
        throw RemoteNotConnectedError()
    }

    func cancelTurn(projectId: String, threadId: String) async throws { throw RemoteNotConnectedError() }

    func respondSurface(projectId: String, threadId: String, answer: AgentSurfaceAnswer) async throws {
        throw RemoteNotConnectedError()
    }
}

/// The desktop's word on an action the phone took in a thread (`threads.write`), as the screen shows it.
enum AgentActionError {
    /// The project is not loaded on the desktop.
    static let projectNotLoaded = -32017
    /// The request waits for no answer: answered already, on the desktop or by another phone, or its turn ended.
    static let alreadyAnswered = -32018
    /// The thread is busy with something a message cannot wait for.
    static let threadBusy = -32019

    /// Whether the error says a permission or a question was answered elsewhere first.
    static func isAlreadyAnswered(_ error: any Error) -> Bool {
        (error as? RemoteRPCError)?.code == alreadyAnswered
    }

    /// What the screen says about a failed action.
    static func message(_ error: any Error) -> String {
        if error is RemoteSessionClosedError {
            return String(localized: "The connection to the desktop dropped. Check the thread before trying again.")
        }
        return switch (error as? RemoteRPCError)?.code {
        case projectNotLoaded:
            String(localized: "The project isn’t open on the desktop. Go back and open it again.")
        case threadBusy:
            String(localized: "The thread is busy on the desktop. Try again in a moment.")
        case RemoteErrorCodes.methodNotFound?, RemoteErrorCodes.capabilityNotNegotiated?:
            String(localized: "Update Beutl on the desktop to reply from the phone.")
        default:
            (error as? RemoteRPCError)?.message ?? error.localizedDescription
        }
    }
}
