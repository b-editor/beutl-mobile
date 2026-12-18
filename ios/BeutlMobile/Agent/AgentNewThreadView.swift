import SwiftUI
import PhotosUI

/// A thread not started yet: what it will run on, then the composer, whose model control chooses the provider, the
/// model and the effort, as T3 Code's mobile app starts a thread (MIT, see THIRD_PARTY_NOTICES.md).
struct AgentNewThreadView: View {
    @Bindable var model: AgentNewThreadModel
    let project: AgentProjectModel
    let onStarted: (String) -> Void
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var showMediaPicker = false
    @State private var pickerItem: PhotosPickerItem?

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
                    if let frame = model.frame {
                        FrameAttachmentChip(frame: frame) { model.frame = nil }
                            .padding(.horizontal, 12)
                    }
                    if let material = model.material {
                        MaterialAttachmentChip(material: material, isUploading: model.isUploadingMaterial) {
                            model.material = nil
                        }
                        .padding(.horizontal, 12)
                    } else if model.isUploadingMaterial {
                        StatusCapsule(text: String(localized: "Sending photo or video…"), symbol: "arrow.up.circle")
                            .padding(.horizontal, 16)
                    }
                    AgentComposer(
                        text: $model.draft, placeholder: String(localized: "Ask anything"),
                        isSending: model.isStarting, canSend: model.provider?.isAvailable == true,
                        onSend: start, onPickMedia: { showMediaPicker = true }
                    ) { form in
                        ProviderModelMenu(model: model, form: form)
                    }
                    .padding(.horizontal, 12)
                }
                .padding(.vertical, 6)
                .frame(maxWidth: maxWidth)
                .frame(maxWidth: .infinity)
                .animation(.easeOut(duration: 0.22), value: model.actionError)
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
