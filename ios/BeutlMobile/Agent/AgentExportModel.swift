import Foundation
import Observation
import Photos
import SwiftUI

/// Starts a project export on the desktop, follows `exports/changed`, and downloads the finished video so the phone
/// can save or share it (#49).
@MainActor
@Observable
final class AgentExportModel {
    enum Phase {
        case idle
        case running(RemoteExport)
        case downloading(RemoteExport)
        case completed(RemoteExport, URL)
        case failed(String)
    }

    let projectId: String
    @ObservationIgnored let source: any AgentSource
    private(set) var phase: Phase = .idle
    @ObservationIgnored private var task: Task<Void, Never>?

    init(projectId: String, source: any AgentSource) {
        self.projectId = projectId
        self.source = source
    }

    var export: RemoteExport? {
        switch phase {
        case .running(let export), .downloading(let export), .completed(let export, _): export
        case .idle, .failed: nil
        }
    }

    var isActive: Bool {
        switch phase {
        case .running, .downloading: true
        case .idle, .completed, .failed: false
        }
    }

    var progress: Double {
        guard let export, export.totalFrames > 0 else { return 0 }
        return min(1, max(0, Double(export.completedFrames) / Double(export.totalFrames)))
    }

    func start(scene: String?) {
        guard !isActive else { return }
        task?.cancel()
        phase = .running(RemoteExport(
            exportId: "", projectId: projectId, scene: scene ?? "", state: .running, completedFrames: 0,
            totalFrames: 0))
        let source = source, projectId = projectId
        task = Task { [weak self] in
            do {
                let changes = await source.exportChanges()
                let initial = try await source.startExport(projectId: projectId, scene: scene)
                guard !Task.isCancelled, let self else { return }
                await handle(initial)
                guard initial.state == .running, !Task.isCancelled else { return }
                for await update in changes where update.exportId == initial.exportId {
                    guard !Task.isCancelled else { return }
                    await handle(update)
                    if update.state != .running { break }
                }
            } catch is CancellationError {
            } catch {
                guard let self, !Task.isCancelled else { return }
                phase = .failed(AgentActionError.message(error))
            }
        }
    }

    func cancel() {
        guard case .running(let export) = phase, !export.exportId.isEmpty else { return }
        Task { [weak self] in
            guard let self else { return }
            do {
                let cancelled = try await source.cancelExport(exportId: export.exportId)
                await handle(cancelled)
            } catch {
                phase = .failed(AgentActionError.message(error))
            }
        }
    }

    func reset() {
        task?.cancel()
        task = nil
        phase = .idle
    }

    private func handle(_ export: RemoteExport) async {
        switch export.state {
        case .running:
            phase = .running(export)
        case .failed:
            phase = .failed(export.message ?? String(localized: "The export failed on the desktop."))
        case .cancelled:
            phase = .failed(export.message ?? String(localized: "The export was cancelled."))
        case .completed:
            guard let offer = export.offerId else {
                phase = .failed(String(localized: "The desktop did not offer the exported video."))
                return
            }
            phase = .downloading(export)
            do {
                let directory = FileManager.default.temporaryDirectory
                    .appendingPathComponent("beutl-exports", isDirectory: true)
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                let destination = directory.appendingPathComponent(
                    export.fileName ?? "\(export.exportId).mp4")
                let url = try await source.downloadExport(offerId: offer, to: destination)
                guard !Task.isCancelled else { return }
                phase = .completed(export, url)
            } catch is CancellationError {
            } catch {
                guard !Task.isCancelled else { return }
                phase = .failed(String(localized: "The exported video could not be downloaded. \(AgentActionError.message(error))"))
            }
        }
    }
}

/// Shows the export's progress, then share and save-to-Photos actions for the finished video.
struct AgentExportSheet: View {
    let model: AgentExportModel
    @Environment(\.dismiss) private var dismiss
    @State private var saveMessage: String?
    @State private var isSaving = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 20) {
                sheetContent
            }
            .padding(28)
            .navigationTitle("Export Video")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
            }
        }
    }

    @ViewBuilder
    private var sheetContent: some View {
        switch model.phase {
        case .idle:
            ProgressView()
        case .running(let export):
            Text("Exporting video…").font(.headline)
            ProgressView(value: model.progress)
            Text(verbatim: "\(export.completedFrames) / \(export.totalFrames)")
            Button("Cancel Export") { model.cancel() }
        case .downloading(let export):
            Text("Saving the exported video to the phone…").font(.headline)
            ProgressView(value: model.progress)
            Text(verbatim: "\(export.completedFrames) / \(export.totalFrames)")
        case .completed(let export, let url):
            Text(export.fileName ?? "Export complete").font(.headline)
            Text(verbatim: url.lastPathComponent)
            ShareLink(item: url) {
                Label("Share", systemImage: "square.and.arrow.up")
            }
            Button("Save to Photos") { saveToPhotos(url) }
            Button("Done") { dismiss() }
        case .failed(let message):
            Text(message).multilineTextAlignment(.center)
            Button("Try Again") { model.reset() }
            Button("Close") { dismiss() }
        }
    }

    private func saveToPhotos(_ url: URL) {
        guard !isSaving else { return }
        isSaving = true
        saveMessage = nil
        Task {
            defer { isSaving = false }
            do {
                let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
                guard status == .authorized || status == .limited else {
                    saveMessage = String(localized: "Photos access is needed to save the video.")
                    return
                }
                try await PHPhotoLibrary.shared().performChanges {
                    PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: url)
                }
                saveMessage = String(localized: "Saved to Photos.")
            } catch {
                saveMessage = error.localizedDescription
            }
        }
    }
}
