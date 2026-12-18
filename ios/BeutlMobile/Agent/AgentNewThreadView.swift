import SwiftUI
import PhotosUI

/// A thread not started yet: what it will run on and a few things to ask, then the composer, whose model control
/// chooses the provider, the model and the effort.
struct AgentNewThreadView: View {
    @Bindable var model: AgentNewThreadModel
    let project: AgentProjectModel
    /// Freezes the preview's frame to mark an area of it for the message; nil while there is no picture to mark.
    var onMarkFrame: (() -> Void)?
    let onStarted: (String) -> Void
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var showMediaPicker = false
    @State private var pickerItem: PhotosPickerItem?

    private var maxWidth: CGFloat { sizeClass == .regular ? 820 : .infinity }

    var body: some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                VStack(spacing: 10) {
                    if let error = model.actionError {
                        StatusCapsule(text: error, symbol: "exclamationmark.circle.fill", tint: BeutlTheme.danger,
                                      dismiss: { model.actionError = nil })
                    }
                    if let provider = model.provider, !provider.isAvailable {
                        StatusCapsule(
                            text: String(localized: "\(provider.name) isn’t set up on the desktop."),
                            symbol: "exclamationmark.triangle.fill", tint: BeutlTheme.attention)
                    }
                    AttachmentTray(
                        frame: model.frame, material: model.material, isUploading: model.isUploadingMaterial,
                        onRemoveFrame: { model.frame = nil }, onRemoveMaterial: { model.material = nil })
                    AgentComposer(
                        text: $model.draft, placeholder: String(localized: "Ask the agent…"),
                        isSending: model.isStarting, canSend: model.provider?.isAvailable == true,
                        onSend: start, onPickMedia: { showMediaPicker = true }, onMarkFrame: onMarkFrame
                    ) { form in
                        ProviderModelMenu(model: model, form: form)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .frame(maxWidth: maxWidth)
                .frame(maxWidth: .infinity)
                .animation(BeutlTheme.appear, value: model.actionError)
            }
            .task { await model.load() }
            .photosPicker(isPresented: $showMediaPicker, selection: $pickerItem,
                          matching: .any(of: [.images, .videos]))
            .onChange(of: pickerItem) { _, item in
                guard let item else { return }
                pickerItem = nil
                Task {
                    guard let url = await loadPickedMediaFile(item) else {
                        model.actionError = String(localized: "The selected photo or video could not be read.")
                        return
                    }
                    defer { try? FileManager.default.removeItem(at: url) }
                    await model.attachMedia(fileURL: url)
                }
            }
    }

    @ViewBuilder
    private var content: some View {
        switch model.loadState {
        case .loading:
            ProgressView().controlSize(.large)
        case .failed(let message):
            EmptyStateView(
                symbol: "exclamationmark.triangle", title: String(localized: "Can't Load the Agents"),
                message: message, tint: BeutlTheme.attention
            ) {
                Button("Try Again") {
                    Task { await model.load() }
                }
                .buttonStyle(.beutl())
            }
        case .loaded:
            ScrollView {
                VStack(spacing: 24) {
                    VStack(spacing: 10) {
                        IconTile(
                            symbol: AgentProviderMark.symbol(model.providerId), tint: BeutlTheme.accentBright,
                            size: 52)
                        Text("New Thread")
                            .font(.title3.weight(.bold))
                            .foregroundStyle(BeutlTheme.textPrimary)
                        if !model.providerLine.isEmpty {
                            Text(model.providerLine)
                                .font(.subheadline)
                                .foregroundStyle(BeutlTheme.textSecondary)
                        }
                    }
                    .multilineTextAlignment(.center)
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Try asking")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(BeutlTheme.textTertiary)
                            .padding(.leading, 4)
                        ForEach(NewThreadSuggestion.all) { suggestion in
                            Button {
                                model.draft = suggestion.text
                            } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: suggestion.symbol)
                                        .font(.system(size: 15, weight: .semibold))
                                        .foregroundStyle(BeutlTheme.accentBright)
                                        .frame(width: 22)
                                    Text(suggestion.text)
                                        .font(.subheadline)
                                        .foregroundStyle(BeutlTheme.textPrimary)
                                        .multilineTextAlignment(.leading)
                                    Spacer(minLength: 0)
                                    Image(systemName: "arrow.up.left")
                                        .font(.system(size: 11, weight: .bold))
                                        .foregroundStyle(BeutlTheme.textTertiary)
                                }
                                .padding(.horizontal, 14)
                                .padding(.vertical, 12)
                                .beutlCard(radius: BeutlTheme.Radius.medium)
                                .contentShape(.rect)
                            }
                            .buttonStyle(CardButtonStyle())
                            .accessibilityHint("Puts this in the message field")
                        }
                    }
                    .frame(maxWidth: 520)
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 28)
                .frame(maxWidth: .infinity)
            }
            .scrollBounceBehavior(.basedOnSize)
            // Centred while it fits; from the top when it does not.
            .defaultScrollAnchor(.center, for: .alignment)
            .defaultScrollAnchor(.top, for: .initialOffset)
        }
    }

    private func start() {
        Task {
            if let threadId = await model.start(in: project) { onStarted(threadId) }
        }
    }
}

/// Something to ask the agent, offered on a new thread to fill the composer.
private struct NewThreadSuggestion: Identifiable {
    let symbol: String
    let text: String

    var id: String { text }

    static var all: [NewThreadSuggestion] {
        [
            NewThreadSuggestion(
                symbol: "scissors", text: String(localized: "Trim the dead air at the start and tighten the cuts.")),
            NewThreadSuggestion(
                symbol: "textformat", text: String(localized: "Add a title card at the start of each section.")),
            NewThreadSuggestion(
                symbol: "camera.filters", text: String(localized: "Match the colours of all the clips to the first one.")),
            NewThreadSuggestion(
                symbol: "music.note", text: String(localized: "Add background music that fits the mood, under the voice.")),
        ]
    }
}

/// The composer's model control in a new thread: a menu of each provider's models, and the model's efforts; its face
/// shows the chosen model and effort.
struct ProviderModelMenu: View {
    @Bindable var model: AgentNewThreadModel
    var form: AgentComposerForm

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
            AgentModelControlLabel(
                providerId: model.providerId,
                label: AgentModelLabel(name: model.model?.name, effort: model.effort), form: form)
        }
        .buttonStyle(.plain)
        // The desktop's order, even when the menu opens upwards from the composer.
        .menuOrder(.fixed)
        .disabled(model.providers.isEmpty)
        .accessibilityLabel("Choose a model")
        .accessibilityValue(model.providerLine)
    }
}
