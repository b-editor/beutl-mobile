import Foundation
import Observation

/// A thread not started yet: the provider, model and effort chosen for it, and its first message. Sending makes the
/// thread on the desktop (`threads/create`) and sends the message in it (`threads/send`), as T3 Code's mobile app
/// starts a thread from a draft (MIT, see THIRD_PARTY_NOTICES.md).
@MainActor
@Observable
final class AgentNewThreadModel {
    enum LoadState: Equatable {
        case loading
        case loaded
        case failed(String)
    }

    let projectId: String
    @ObservationIgnored private let source: any AgentSource

    private(set) var loadState: LoadState = .loading
    /// The providers the desktop offers, those whose CLI it found first.
    private(set) var providers: [RemoteAgentProvider] = []
    private(set) var providerId: String?
    private(set) var modelId: String?
    /// The reasoning effort; nil for the model's default.
    var effort: String?
    var draft = ""
    /// A preview frame attached to the thread's first message.
    var frame: RemoteFrameAttachment?
    /// A photo or video imported into the project's materials, attached to the thread's first message.
    var material: RemoteMaterial?
    private(set) var isUploadingMaterial = false
    private(set) var isStarting = false
    /// Why the thread could not be started, until dismissed.
    var actionError: String?

    init(projectId: String, source: any AgentSource) {
        self.projectId = projectId
        self.source = source
    }

    var provider: RemoteAgentProvider? { providers.first { $0.id == providerId } }
    var model: RemoteAgentModel? { provider?.models.first { $0.id == modelId } }

    var canStart: Bool {
        provider?.isAvailable == true && !isStarting && !isUploadingMaterial
            && !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// `agents/providers`, choosing the desktop's default provider and its default model.
    func load() async {
        guard providers.isEmpty else { return }
        loadState = .loading
        do {
            let result = try await source.providers()
            providers = result.providers
            let fallback = result.providers.first { $0.isAvailable } ?? result.providers.first
            choose(providerId: result.providers.first { $0.id == result.defaultProviderId }?.id ?? fallback?.id)
            loadState = .loaded
        } catch is CancellationError {
        } catch {
            loadState = .failed(AgentActionError.message(error))
        }
    }

    /// Chooses a provider and its default model.
    func choose(providerId: String?) {
        self.providerId = providerId
        let models = provider?.models ?? []
        choose(modelId: (models.first { $0.isDefault == true } ?? models.first)?.id)
    }

    /// Chooses a provider and one of its models.
    func choose(providerId: String, modelId: String) {
        self.providerId = providerId
        choose(modelId: modelId)
    }

    /// "Claude Code · Claude Opus 5.5 · High".
    var providerLine: String {
        guard let provider else { return "" }
        return [provider.name, model?.name, effort.map { AgentEffort.label($0) }].compactMap(\.self)
            .joined(separator: " · ")
    }

    /// Chooses a model of the provider and its default effort.
    func choose(modelId: String?) {
        self.modelId = modelId
        effort = model?.defaultReasoningEffort
    }

    /// Makes the thread and sends the draft in it. Returns the thread's ID once it exists, even when the message then
    /// fails: the thread model keeps the message and says why.
    func start(in project: AgentProjectModel) async -> String? {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        let frame = frame
        let material = material
        guard canStart, let providerId else { return nil }
        isStarting = true
        defer { isStarting = false }
        let threadId: String
        do {
            threadId = try await source.createThread(
                projectId: projectId, providerId: providerId, model: modelId, reasoningEffort: effort)
        } catch {
            actionError = AgentActionError.message(error)
            return nil
        }
        actionError = nil
        if draft.trimmingCharacters(in: .whitespacesAndNewlines) == text { draft = "" }
        if self.frame == frame { self.frame = nil }
        if self.material == material { self.material = nil }
        let thread = project.threadModel(for: threadId)
        thread.draft = text
        thread.frame = frame
        thread.material = material
        if let leftover = self.material, thread.material == nil {
            thread.material = leftover
            self.material = nil
        }
        await thread.send()
        return threadId
    }

    /// Uploads a picked photo or video and imports it into the project's resources as a material.
    func attachMedia(fileURL: URL, name: String? = nil) async {
        guard !isUploadingMaterial else { return }
        isUploadingMaterial = true
        material = nil
        defer { isUploadingMaterial = false }
        do {
            material = try await source.importMaterial(projectId: projectId, fileURL: fileURL, name: name)
            actionError = nil
        } catch is CancellationError {
        } catch {
            actionError = String(localized: "The photo or video could not be sent. \(AgentActionError.message(error))")
        }
    }
}
