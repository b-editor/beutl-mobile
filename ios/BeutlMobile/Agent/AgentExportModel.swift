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
        /// The video is on this phone, and stays there for as long as this phase holds it.
        case completed(RemoteExport, ExportedVideos.Video)
        /// The desktop finished the export, but the video did not reach this phone.
        case downloadFailed(RemoteExport, String)
        case failed(String)
    }

    let projectId: String
    @ObservationIgnored let source: any AgentSource
    @ObservationIgnored private let videos: ExportedVideos
    /// How often a running export is asked for, in case a notification was lost.
    @ObservationIgnored private let pollInterval: Duration
    private(set) var phase: Phase = .idle
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var attempt = 0
    @ObservationIgnored private var lastScene: String?
    /// The export this model follows, until it has ended.
    @ObservationIgnored private var currentExportId: String?

    init(
        projectId: String, source: any AgentSource, videos: ExportedVideos = .shared,
        pollInterval: Duration = .seconds(2)
    ) {
        self.projectId = projectId
        self.source = source
        self.videos = videos
        self.pollInterval = pollInterval
    }

    var export: RemoteExport? {
        switch phase {
        case .running(let export), .downloading(let export), .completed(let export, _), .downloadFailed(let export, _):
            export
        case .idle, .failed: nil
        }
    }

    var isActive: Bool {
        switch phase {
        case .running, .downloading: true
        case .idle, .completed, .downloadFailed, .failed: false
        }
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
        let source = source, projectId = projectId, pollInterval = pollInterval
        task = Task { [weak self] in
            do {
                let notifications = await source.exportChanges()
                let initial = try await source.startExport(projectId: projectId, scene: scene)
                guard !Task.isCancelled, let self, self.attempt == myAttempt else { return }
                self.currentExportId = initial.exportId
                await self.handle(initial, attempt: myAttempt)
                guard initial.state == .running, !Task.isCancelled else { return }
                // One loop reads the notifications and the answers of the poll, so that the end of the export, which
                // both tell, starts one download.
                let (updates, continuation) = AsyncStream.makeStream(of: RemoteExport.self)
                let watch = Task {
                    for await update in notifications where update.exportId == initial.exportId {
                        continuation.yield(update)
                    }
                    continuation.finish()
                }
                let poll = Task { [weak self] in
                    while (try? await Task.sleep(for: pollInterval)) != nil,
                          self?.isRunning(initial.exportId) == true {
                        if let update = try? await source.exportStatus(exportId: initial.exportId) {
                            continuation.yield(update)
                        }
                    }
                }
                defer { watch.cancel(); poll.cancel() }
                for await update in updates {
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

    /// Tries again what failed: the download of a finished export, or else the export.
    func retry() {
        guard !isActive else { return }
        if case .downloadFailed(let export, _) = phase {
            downloadAgain(export)
        } else {
            start(scene: lastScene)
        }
    }

    /// Downloads a finished export again. The desktop keeps it for a while; once it is gone, the scene is exported
    /// again.
    private func downloadAgain(_ export: RemoteExport) {
        task?.cancel()
        attempt += 1
        let myAttempt = attempt
        phase = .downloading(export)
        let source = source
        task = Task { [weak self] in
            do {
                // Asked before the download, which the desktop refuses in the same way for an export that is gone and
                // for one that needs a direct transport: only the second is worth the wait for one.
                let current = try await source.exportStatus(exportId: export.exportId)
                await self?.download(current, attempt: myAttempt)
            } catch {
                guard let self, !Task.isCancelled, self.attempt == myAttempt else { return }
                if (error as? RemoteRPCError)?.code == RemoteErrorCodes.invalidParams {
                    self.phase = .idle
                    self.start(scene: self.lastScene)
                } else {
                    self.phase = Self.downloadFailed(export, error)
                }
            }
        }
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

    /// Shows what the desktop says about the export this model follows. Its end is told more than once and counts once,
    /// also after a request to cancel it has failed: the export goes on then.
    private func handle(_ export: RemoteExport, attempt: Int) async {
        guard self.attempt == attempt, export.exportId == currentExportId else { return }
        if export.state != .running { currentExportId = nil }
        switch export.state {
        case .running:
            phase = .running(export)
        case .failed:
            phase = .failed(export.message ?? String(localized: "The export failed on the desktop."))
        case .cancelled:
            phase = .failed(export.message ?? String(localized: "The export was cancelled."))
        case .completed:
            await download(export, attempt: attempt)
        }
    }

    private func download(_ export: RemoteExport, attempt: Int) async {
        guard self.attempt == attempt else { return }
        guard let offer = export.offerId else {
            phase = .failed(String(localized: "The desktop did not offer the exported video."))
            return
        }
        phase = .downloading(export)
        let video = videos.newVideo()
        videos.removeUnused()
        do {
            try FileManager.default.createDirectory(
                at: video.url.deletingLastPathComponent(), withIntermediateDirectories: true)
            _ = try await source.downloadExport(offerId: offer, to: video.url)
            guard !Task.isCancelled, self.attempt == attempt else { return }
            phase = .completed(export, video)
        } catch is CancellationError {
        } catch {
            guard !Task.isCancelled, self.attempt == attempt else { return }
            // The file is moved into place before downloadFinish; keep a finished local video even when the
            // desktop acknowledgment was lost, without claiming the desktop confirmed it.
            if FileManager.default.fileExists(atPath: video.url.path) {
                phase = .completed(export, video)
            } else {
                phase = Self.downloadFailed(export, error)
            }
        }
    }

    private static func downloadFailed(_ export: RemoteExport, _ error: any Error) -> Phase {
        .downloadFailed(
            export, String(localized: "The desktop finished the export. \(AgentActionError.message(error))"))
    }
}

/// Shows the export's progress as a ring, then share and save-to-Photos actions for the finished video.
struct AgentExportSheet: View {
    let model: AgentExportModel
    @Environment(\.dismiss) private var dismiss
    @State private var saveMessage: String?
    @State private var isSaving = false
    @State private var saved = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 22) {
                // Scrolls when the text does not fit, as with a large text size.
                ScrollView {
                    VStack(spacing: 22) {
                        ring
                            .padding(.top, 8)
                        VStack(spacing: 6) {
                            Text(title)
                                .font(.title3.weight(.bold))
                                .foregroundStyle(BeutlTheme.textPrimary)
                                .multilineTextAlignment(.center)
                            if let detail {
                                Text(detail)
                                    .font(.subheadline)
                                    .monospacedDigit()
                                    .foregroundStyle(BeutlTheme.textSecondary)
                                    .multilineTextAlignment(.center)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity)
                }
                .scrollBounceBehavior(.basedOnSize)
                actions
            }
            .padding(.horizontal, 24)
            .padding(.top, 12)
            .padding(.bottom, 16)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(BeutlTheme.background)
            .navigationTitle("Export Video")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close", systemImage: "xmark") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private var ring: some View {
        ZStack {
            Circle()
                .stroke(BeutlTheme.surfaceHigh, lineWidth: 8)
            Circle()
                .trim(from: 0, to: ringProgress)
                .stroke(ringColor, style: StrokeStyle(lineWidth: 8, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .animation(.smooth(duration: 0.4), value: ringProgress)
            Group {
                switch model.phase {
                case .running, .downloading:
                    Text(model.progress, format: .percent.precision(.fractionLength(0)))
                        .font(.title2.weight(.bold))
                        .monospacedDigit()
                        .contentTransition(.numericText())
                case .completed:
                    Image(systemName: "checkmark")
                        .font(.system(size: 34, weight: .bold))
                        .foregroundStyle(BeutlTheme.online)
                        .transition(.scale.combined(with: .opacity))
                case .downloadFailed, .failed:
                    Image(systemName: "exclamationmark")
                        .font(.system(size: 34, weight: .bold))
                        .foregroundStyle(BeutlTheme.danger)
                case .idle:
                    ProgressView()
                }
            }
            .foregroundStyle(BeutlTheme.textPrimary)
        }
        .frame(width: 112, height: 112)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(ringValue)
    }

    /// What VoiceOver reads for the ring: the frame count or the outcome, else the percentage it draws.
    private var ringValue: String {
        if let detail { return detail }
        switch model.phase {
        case .running, .downloading: return model.progress.formatted(.percent.precision(.fractionLength(0)))
        case .idle, .completed, .downloadFailed, .failed: return ""
        }
    }

    private var ringProgress: Double {
        switch model.phase {
        case .running, .downloading: model.progress
        case .completed: 1
        case .downloadFailed, .failed, .idle: 0
        }
    }

    private var ringColor: Color {
        switch model.phase {
        case .completed: BeutlTheme.online
        case .downloadFailed, .failed: BeutlTheme.danger
        default: BeutlTheme.accent
        }
    }

    private var title: String {
        switch model.phase {
        case .idle: String(localized: "Starting the export…")
        case .running: String(localized: "Exporting on the desktop…")
        case .downloading: String(localized: "Saving to this phone…")
        case .completed(let export, _): export.fileName ?? String(localized: "Export complete")
        case .downloadFailed: String(localized: "The download didn’t finish")
        case .failed: String(localized: "The export didn’t finish")
        }
    }

    private var detail: String? {
        switch model.phase {
        case .running(let export), .downloading(let export):
            guard export.totalFrames > 0 else { return nil }
            return String(localized: "\(export.completedFrames) of \(export.totalFrames) frames")
        case .completed:
            return saveMessage ?? String(localized: "Share it, or keep it in Photos.")
        case .downloadFailed(_, let message), .failed(let message):
            return message
        case .idle:
            return nil
        }
    }

    @ViewBuilder
    private var actions: some View {
        VStack(spacing: 10) {
            switch model.phase {
            case .idle, .downloading:
                EmptyView()
            case .running:
                Button("Cancel Export", role: .destructive) { model.cancel() }
                    .buttonStyle(.beutl(.destructive, fills: true))
            case .completed(_, let video):
                ShareLink(item: video.url) {
                    Label("Share", systemImage: "square.and.arrow.up")
                }
                .buttonStyle(.beutl(.primary, fills: true))
                Button {
                    saveToPhotos(video)
                } label: {
                    BusyLabel(
                        title: saved ? String(localized: "Saved to Photos") : String(localized: "Save to Photos"),
                        systemImage: saved ? "checkmark" : "photo.on.rectangle", isBusy: isSaving)
                }
                .buttonStyle(.beutl(.secondary, fills: true))
                .disabled(isSaving || saved)
            case .downloadFailed, .failed:
                Button("Try Again") { model.retry() }
                    .buttonStyle(.beutl(.primary, fills: true))
            }
        }
        .frame(maxWidth: 420)
    }

    private func saveToPhotos(_ video: ExportedVideos.Video) {
        guard !isSaving else { return }
        guard FileManager.default.fileExists(atPath: video.url.path) else {
            saveMessage = String(localized: "The exported video file is no longer available.")
            return
        }
        isSaving = true
        saveMessage = nil
        Task { @MainActor in
            // Holds the video until Photos has it, also when the next export has begun.
            defer { withExtendedLifetime(video) { isSaving = false } }
            do {
                let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
                guard status == .authorized || status == .limited else {
                    saveMessage = String(localized: "Photos access is needed to save the video.")
                    return
                }
                try await PHPhotoLibrary.shared().performChanges { @Sendable in
                    let request = PHAssetCreationRequest.forAsset()
                    request.addResource(with: .video, fileURL: video.url, options: nil)
                }
                saveMessage = String(localized: "Saved to Photos.")
                saved = true
            } catch {
                saveMessage = error.localizedDescription
            }
        }
    }
}
