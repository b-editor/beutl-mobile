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
    @ObservationIgnored private var attempt = 0
    @ObservationIgnored private var lastScene: String?
    @ObservationIgnored private var currentExportId: String?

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

    var isIdle: Bool {
        if case .idle = phase { return true }
        return false
    }

    var progress: Double {
        guard let export, export.totalFrames > 0 else { return 0 }
        return min(1, max(0, Double(export.completedFrames) / Double(export.totalFrames)))
    }

    func start(scene: String?) {
        guard !isActive else { return }
        lastScene = scene
        task?.cancel()
        attempt += 1
        let myAttempt = attempt
        currentExportId = nil
        phase = .running(RemoteExport(
            exportId: "", projectId: projectId, scene: scene ?? "", state: .running, completedFrames: 0,
            totalFrames: 0))
        let source = source, projectId = projectId
        task = Task { [weak self] in
            do {
                let changes = await source.exportChanges()
                let initial = try await source.startExport(projectId: projectId, scene: scene)
                guard !Task.isCancelled, let self, self.attempt == myAttempt else { return }
                self.currentExportId = initial.exportId
                await self.handle(initial, attempt: myAttempt)
                guard initial.state == .running, !Task.isCancelled else { return }
                let poll = Task { [weak self] in
                    while !Task.isCancelled {
                        try? await Task.sleep(for: .seconds(2))
                        guard let self, self.attempt == myAttempt, self.currentExportId == initial.exportId,
                              self.isActive else { return }
                        guard let update = try? await self.source.exportStatus(exportId: initial.exportId) else {
                            continue
                        }
                        if update.state != .running {
                            await self.handle(update, attempt: myAttempt)
                            return
                        }
                    }
                }
                defer { poll.cancel() }
                for await update in changes where update.exportId == initial.exportId {
                    guard !Task.isCancelled, self.attempt == myAttempt else { return }
                    await self.handle(update, attempt: myAttempt)
                    if update.state != .running { return }
                }
                guard !Task.isCancelled, self.attempt == myAttempt else { return }
                await self.reconcile(exportId: initial.exportId, attempt: myAttempt)
            } catch is CancellationError {
            } catch {
                guard let self, !Task.isCancelled, self.attempt == myAttempt else { return }
                self.phase = .failed(AgentActionError.message(error))
            }
        }
    }

    func cancel() {
        guard case .running(let export) = phase, !export.exportId.isEmpty else { return }
        let myAttempt = attempt
        let exportId = export.exportId
        Task { [weak self] in
            guard let self else { return }
            do {
                let cancelled = try await self.source.cancelExport(exportId: exportId)
                guard self.attempt == myAttempt, self.currentExportId == exportId, self.isRunning(exportId) else {
                    return
                }
                await self.handle(cancelled, attempt: myAttempt)
            } catch {
                guard self.attempt == myAttempt, self.currentExportId == exportId, self.isRunning(exportId) else {
                    return
                }
                self.phase = .failed(AgentActionError.message(error))
            }
        }
    }

    func retry() {
        guard !isActive else { return }
        let scene = lastScene
        task?.cancel()
        task = nil
        attempt += 1
        phase = .idle
        start(scene: scene)
    }

    func reset() {
        task?.cancel()
        task = nil
        attempt += 1
        currentExportId = nil
        phase = .idle
    }

    private func isRunning(_ exportId: String) -> Bool {
        if case .running(let current) = phase { return current.exportId == exportId }
        return false
    }

    private func reconcile(exportId: String, attempt: Int) async {
        do {
            let current = try await source.exportStatus(exportId: exportId)
            guard self.attempt == attempt, currentExportId == exportId else { return }
            await handle(current, attempt: attempt)
        } catch {
            guard self.attempt == attempt, currentExportId == exportId else { return }
            phase = .failed(String(localized: "The desktop connection ended before the export result arrived. Check the desktop and try again."))
        }
    }

    private func handle(_ export: RemoteExport, attempt: Int) async {
        guard self.attempt == attempt else { return }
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
            let directory = FileManager.default.temporaryDirectory
                .appendingPathComponent("beutl-exports", isDirectory: true)
            let destination = directory.appendingPathComponent("\(export.exportId).mp4")
            do {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                let url = try await source.downloadExport(offerId: offer, to: destination)
                guard !Task.isCancelled, self.attempt == attempt else { return }
                phase = .completed(export, url)
            } catch is CancellationError {
            } catch {
                guard !Task.isCancelled, self.attempt == attempt else { return }
                // The file is moved into place before downloadFinish; keep a finished local video even when the
                // desktop acknowledgment was lost, without claiming the desktop confirmed it.
                if FileManager.default.fileExists(atPath: destination.path) {
                    phase = .completed(export, destination)
                } else {
                    phase = .failed(String(localized: "The exported video could not be downloaded. \(AgentActionError.message(error))"))
                }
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
            ShareLink(item: url) {
                Label("Share", systemImage: "square.and.arrow.up")
            }
            Button {
                saveToPhotos(url)
            } label: {
                Text(isSaving ? "Saving…" : "Save to Photos")
            }
            .disabled(isSaving)
            if let saveMessage {
                Text(saveMessage)
                    .font(.footnote)
                    .multilineTextAlignment(.center)
            }
            Button("Done") { dismiss() }
        case .failed(let message):
            Text(message).multilineTextAlignment(.center)
            Button("Try Again") { model.retry() }
            Button("Close") { dismiss() }
        }
    }

    private func saveToPhotos(_ url: URL) {
        guard !isSaving else { return }
        guard FileManager.default.fileExists(atPath: url.path) else {
            saveMessage = String(localized: "The exported video file is no longer available.")
            return
        }
        isSaving = true
        saveMessage = nil
        Task { @MainActor in
            defer { isSaving = false }
            do {
                let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
                guard status == .authorized || status == .limited else {
                    saveMessage = String(localized: "Photos access is needed to save the video.")
                    return
                }
                try await PHPhotoLibrary.shared().performChanges { @Sendable in
                    let request = PHAssetCreationRequest.forAsset()
                    request.addResource(with: .video, fileURL: url, options: nil)
                }
                saveMessage = String(localized: "Saved to Photos.")
            } catch {
                saveMessage = error.localizedDescription
            }
        }
    }
}
