import SwiftUI
import PhotosUI

/// The agent's composer under the preview's timeline. It sends to what the agent screen shows, the thread or the new
/// thread's draft, holding that one's unsent text, and calls `onSent` once the desktop takes the message. A refusal
/// keeps the text and says why over the composer, as the agent screen does.
struct PreviewAgentComposer: View {
    @Bindable var project: AgentProjectModel
    let onSent: () -> Void
    @State private var isSending = false
    @State private var showMediaPicker = false
    @State private var pickerItem: PhotosPickerItem?

    var body: some View {
        VStack(spacing: 10) {
            if let error = actionError {
                StatusCapsule(text: error, symbol: "exclamationmark.circle", tint: BeutlTheme.missing,
                              dismiss: dismissError)
            }
            if let frame = project.composerFrame {
                FrameAttachmentChip(frame: frame) { project.composerFrame = nil }
            }
            if let material = project.composerMaterial {
                MaterialAttachmentChip(material: material, isUploading: project.composerIsUploadingMaterial) {
                    project.composerMaterial = nil
                }
            } else if project.composerIsUploadingMaterial {
                StatusCapsule(text: String(localized: "Sending photo or video…"), symbol: "arrow.up.circle")
            }
            composer
        }
        .animation(.easeOut(duration: 0.22), value: actionError)
        .photosPicker(isPresented: $showMediaPicker, selection: $pickerItem,
                      matching: .any(of: [.images, .videos]))
        .onChange(of: pickerItem) { _, item in
            guard let item else { return }
            pickerItem = nil
            let target = project.composerTarget
            let draft = project.newThread
            Task {
                guard let url = await loadPickedMediaFile(item) else {
                    project.setComposerError(String(localized: "The selected photo or video could not be read."))
                    return
                }
                defer { try? FileManager.default.removeItem(at: url) }
                await project.attachComposerMedia(fileURL: url, target: target, draft: draft)
            }
        }
    }

    @ViewBuilder
    private var composer: some View {
        switch project.composerTarget {
        case .thread(let id):
            let thread = project.threadModel(for: id)
            AgentComposer(
                text: $project.composerDraft, placeholder: String(localized: "Ask anything"),
                isRunning: thread.isRunning, isSending: isSending || thread.isSending || thread.isStopping,
                canSend: !project.composerIsUploadingMaterial,
                onSend: send, onStop: { Task { await thread.stop() } },
                onPickMedia: { showMediaPicker = true }
            ) { form in
                if let modelName = thread.timeline.model ?? project.thread(id)?.model {
                    ThreadModelMenu(
                        providerId: project.thread(id)?.provider, modelName: modelName, effort: thread.timeline.effort,
                        form: form)
                }
            }
        case .newThread:
            if let draft = project.newThread {
                AgentComposer(
                    text: $project.composerDraft, placeholder: String(localized: "Ask anything"),
                    isSending: isSending || draft.isStarting,
                    canSend: draft.provider?.isAvailable == true && !project.composerIsUploadingMaterial,
                    onSend: send, onPickMedia: { showMediaPicker = true }
                ) { form in
                    ProviderModelMenu(model: draft, form: form)
                }
            }
        case .noThread:
            AgentComposer(
                text: $project.composerDraft, placeholder: String(localized: "Ask anything"), canSend: false,
                onSend: {}
            ) { _ in EmptyView() }
        }
    }

    private var actionError: String? {
        switch project.composerTarget {
        case .thread(let id): project.threadModel(for: id).actionError
        case .newThread: project.newThread?.actionError
        case .noThread: nil
        }
    }

    private func dismissError() {
        switch project.composerTarget {
        case .thread(let id): project.threadModel(for: id).actionError = nil
        case .newThread: project.newThread?.actionError = nil
        case .noThread: break
        }
    }

    private func send() {
        guard !isSending else { return }
        isSending = true
        Task {
            let next = await project.sendFromComposer()
            isSending = false
            if next == .agent { onSent() }
        }
    }
}
