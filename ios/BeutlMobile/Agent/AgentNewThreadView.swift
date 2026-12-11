import SwiftUI

/// Opens a new thread's draft in the project shown.
struct AgentNewThreadRoute: Hashable {}

/// A new thread on a phone: its draft until the first message makes it, then the thread itself, in the same place so
/// going back returns to the list.
struct AgentNewThreadScreen: View {
    let project: AgentProjectModel
    let backdrop: any AgentBackdropSource
    @State private var draft: AgentNewThreadModel
    @State private var threadId: String?

    init(project: AgentProjectModel, backdrop: any AgentBackdropSource) {
        self.project = project
        self.backdrop = backdrop
        _draft = State(initialValue: project.makeNewThread())
    }

    var body: some View {
        if let threadId {
            AgentThreadScreen(project: project, threadId: threadId, backdrop: backdrop)
        } else {
            AgentNewThreadView(model: draft, project: project) { threadId = $0 }
                .background { AgentBackdropView(source: backdrop) }
                .navigationTitle("New Thread")
                .navigationBarTitleDisplayMode(.inline)
        }
    }
}

/// A thread's screen on a phone, with its title and provider in the navigation bar.
struct AgentThreadScreen: View {
    let project: AgentProjectModel
    let threadId: String
    let backdrop: any AgentBackdropSource

    var body: some View {
        let summary = project.thread(threadId)
        AgentThreadView(model: project.threadModel(for: threadId), threadModelName: summary?.model)
            .background { AgentBackdropView(source: backdrop) }
            .navigationTitle(summary.map { AgentThreadRow(thread: $0).title } ?? String(localized: "New Thread"))
            .navigationSubtitle(summary.map { AgentThreadRow(thread: $0).providerLine } ?? "")
            .navigationBarTitleDisplayMode(.inline)
    }
}

/// A thread not started yet: what it will run on, then the composer, whose model control chooses the provider, the
/// model and the effort, as T3 Code's mobile app starts a thread (MIT, see THIRD_PARTY_NOTICES.md).
struct AgentNewThreadView: View {
    @Bindable var model: AgentNewThreadModel
    let project: AgentProjectModel
    let onStarted: (String) -> Void
    @Environment(\.horizontalSizeClass) private var sizeClass

    private var maxWidth: CGFloat { sizeClass == .regular ? 960 : .infinity }

    var body: some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                VStack(spacing: 12) {
                    if let error = model.actionError {
                        StatusCapsule(text: error, symbol: "exclamationmark.circle", tint: BeutlTheme.missing,
                                      dismiss: { model.actionError = nil })
                    }
                    if let provider = model.provider, !provider.isAvailable {
                        StatusCapsule(
                            text: String(localized: "\(provider.name) isn’t set up on the desktop."),
                            symbol: "exclamationmark.triangle", tint: BeutlTheme.attention)
                    }
                    AgentComposer(
                        text: $model.draft, placeholder: String(localized: "Ask anything"),
                        isSending: model.isStarting, canSend: model.provider?.isAvailable == true,
                        onSend: start
                    ) {
                        ProviderModelMenu(model: model)
                    }
                    .padding(.horizontal, 12)
                }
                .padding(.vertical, 6)
                .frame(maxWidth: maxWidth)
                .frame(maxWidth: .infinity)
                .animation(.easeOut(duration: 0.22), value: model.actionError)
            }
            .task { await model.load() }
    }

    @ViewBuilder
    private var content: some View {
        switch model.loadState {
        case .loading:
            ProgressView().controlSize(.large)
        case .failed(let message):
            ContentUnavailableView {
                Label("Can't Load the Agents", systemImage: "exclamationmark.triangle")
            } description: {
                Text(message)
            } actions: {
                Button("Try Again") {
                    Task { await model.load() }
                }
                .buttonStyle(.glassProminent)
            }
        case .loaded:
            VStack(spacing: 6) {
                Image(systemName: "bubble.left.and.text.bubble.right")
                    .font(.system(size: 40))
                    .foregroundStyle(AgentPalette.muted)
                    .padding(.bottom, 8)
                Text(model.providerLine)
                    .font(.headline)
                Text("Ask the agent to edit this project.")
                    .font(.subheadline)
                    .foregroundStyle(AgentPalette.muted)
            }
            .multilineTextAlignment(.center)
            .padding(.horizontal, 32)
        }
    }

    private func start() {
        Task {
            if let threadId = await model.start(in: project) { onStarted(threadId) }
        }
    }
}

/// The composer's model control in a new thread: a menu of each provider's models, and the model's efforts.
struct ProviderModelMenu: View {
    @Bindable var model: AgentNewThreadModel

    var body: some View {
        Menu {
            ForEach(model.providers, id: \.id) { provider in
                Section(provider.isAvailable
                        ? provider.name : String(localized: "\(provider.name) (not set up on the desktop)")) {
                    ForEach(provider.models, id: \.id) { option in
                        Button {
                            model.choose(providerId: provider.id, modelId: option.id)
                        } label: {
                            if provider.id == model.providerId, option.id == model.modelId {
                                Label(option.name, systemImage: "checkmark")
                            } else {
                                Text(option.name)
                            }
                        }
                        .disabled(!provider.isAvailable)
                    }
                }
            }
            if let efforts = model.model?.reasoningEfforts, !efforts.isEmpty {
                Picker("Effort", selection: $model.effort) {
                    ForEach(efforts, id: \.self) { effort in
                        Text(AgentEffort.label(effort)).tag(Optional(effort))
                    }
                }
                .pickerStyle(.menu)
            }
        } label: {
            Image(systemName: "cpu")
                .font(.system(size: 16))
                .frame(width: 44, height: 44)
        }
        // The desktop's order, even when the menu opens upwards from the composer.
        .menuOrder(.fixed)
        .disabled(model.providers.isEmpty)
        .accessibilityLabel("Choose a model")
        .accessibilityValue(model.providerLine)
    }
}
