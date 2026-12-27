import Foundation
import Testing
@testable import BeutlMobile

/// Exporting a scene from the phone, over the fake source: what Try Again repeats after each kind of failure, and how
/// long a video stays on the phone.
@MainActor
final class AgentExportModelTests {
    private let source = FakeAgentSource()
    private let videos = ExportedVideos(
        directory: FileManager.default.temporaryDirectory.appending(path: "exports-\(UUID().uuidString)"))

    deinit { videos.removeAll() }

    private func makeModel(pollInterval: Duration = .seconds(2)) -> AgentExportModel {
        AgentExportModel(projectId: "p", source: source, videos: videos, pollInterval: pollInterval)
    }

    private func finish(_ model: AgentExportModel) async throws {
        try await eventually("the export to finish or fail") { await MainActor.run { !model.isActive } }
    }

    /// Exports a scene whose first download fails, and returns the finished export the phone did not get.
    private func exportWithFailedDownload(_ model: AgentExportModel) async throws -> RemoteExport {
        await source.failNextDownload(RemoteHostOfflineError())
        model.start(scene: "Scenes/Intro.scene")
        try await finish(model)
        return try #require(undelivered(model))
    }

    /// The export whose download failed, when that is what the sheet shows.
    private func undelivered(_ model: AgentExportModel) -> RemoteExport? {
        if case .downloadFailed(let export, _) = model.phase { export } else { nil }
    }

    /// The finished export, when its video is on the phone.
    private func delivered(_ model: AgentExportModel) throws -> RemoteExport? {
        guard case .completed(let export, let video) = model.phase else { return nil }
        #expect(try String(contentsOf: video.url, encoding: .utf8) == "fake exported video")
        return export
    }

    /// Exports a scene and returns where its video is.
    private func export(_ model: AgentExportModel) async throws -> URL {
        model.start(scene: nil)
        try await finish(model)
        guard case .completed(_, let video) = model.phase else { throw TimedOut(description: "\(model.phase)") }
        return video.url
    }

    private func isOnThePhone(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

    @Test func aFailedDownloadIsTriedAgainWithoutAnotherExport() async throws {
        let model = makeModel()
        let export = try await exportWithFailedDownload(model)

        model.retry()
        #expect(model.isActive)
        try await finish(model)
        #expect(try delivered(model) == export)
        #expect(await source.startedExports == [export])
        #expect(await source.downloadedOffers == [export.offerId, export.offerId])
    }

    @Test func exportsAgainWhenTheDesktopNoLongerHasTheVideo() async throws {
        let model = makeModel()
        let export = try await exportWithFailedDownload(model)
        await source.forgetExports()

        model.retry()
        try await finish(model)
        let again = try #require(try delivered(model))
        #expect(again.exportId != export.exportId)
        #expect(again.scene == "Scenes/Intro.scene")
        #expect(await source.startedExports == [export, again])
        // The download of the lost export is not asked for again.
        #expect(await source.downloadedOffers == [export.offerId, again.offerId])
    }

    @Test func aFinishedExportIsKeptWhileTheDesktopIsAway() async throws {
        let model = makeModel()
        let export = try await exportWithFailedDownload(model)
        await source.failNextAction(RemoteHostOfflineError())

        model.retry()
        try await finish(model)
        #expect(undelivered(model) == export)
        model.retry()
        try await finish(model)
        #expect(try delivered(model) == export)
        #expect(await source.startedExports == [export])
    }

    /// Both the notification and the answers to the model's own questions tell the end of an export.
    @Test(arguments: [true, false]) func aFinishedExportIsDownloadedOnce(theNotificationArrives: Bool) async throws {
        let model = makeModel(pollInterval: .milliseconds(5))
        await source.holdExports()
        await source.holdDownloads()
        model.start(scene: nil)
        try await eventually("the export to be asked for") { [source] in await source.statusRequests > 0 }
        await source.finishExports(notifies: theNotificationArrives)
        try await eventually("the download") { [source] in await !source.downloadedOffers.isEmpty }

        // The video is on its way for as long as several more questions would take.
        try await Task.sleep(for: .milliseconds(100))
        #expect(await source.downloadedOffers.count == 1)
        await source.releaseDownloads()
        try await finish(model)
        let started = await source.startedExports
        #expect(try delivered(model) == started.first)
        #expect(await source.downloadedOffers.count == 1)
    }

    /// Starts an export that runs until the source finishes it.
    private func startRunningExport(_ model: AgentExportModel) async throws {
        await source.holdExports()
        model.start(scene: nil)
        try await eventually("the export to run") { await MainActor.run { model.export?.exportId.isEmpty == false } }
    }

    /// A model follows its export until it hears of the end, and stays in memory for as long.
    @Test func aCancelledExportLetsGoOfItsModel() async throws {
        weak var closed: AgentExportModel?
        do {
            let model = makeModel(pollInterval: .seconds(3600))
            closed = model
            try await startRunningExport(model)
            model.cancel()
            try await finish(model)
        }
        for _ in 0..<pollBudget where closed != nil {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(closed == nil)
    }

    /// The request got lost, not the export: the desktop goes on with it.
    @Test func aVideoStillArrivesWhenCancellingFailed() async throws {
        // Asks nothing by itself: on a slow machine, such a question took the failure meant for the request to cancel.
        let model = makeModel(pollInterval: .seconds(3600))
        try await startRunningExport(model)
        await source.failNextAction(RemoteHostOfflineError())
        model.cancel()
        try await finish(model)
        guard case .failed = model.phase else {
            Issue.record("Expected a failure, got \(model.phase)")
            return
        }

        await source.finishExports()
        try await eventually("the video") {
            await MainActor.run { if case .completed = model.phase { true } else { false } }
        }
        let started = await source.startedExports
        #expect(try delivered(model) == started.first)
        #expect(await source.downloadedOffers.count == 1)
    }

    @Test func stopsAskingForAnExportThatIsGone() async throws {
        let model = makeModel(pollInterval: .milliseconds(5))
        try await startRunningExport(model)
        try await eventually("the export to be asked for") { [source] in await source.statusRequests > 0 }
        // As after a restart of the desktop.
        await source.forgetExports()
        model.cancel()
        try await finish(model)
        try await eventually("the questions to end", polls: 20) { [source] in
            let asked = await source.statusRequests
            try? await Task.sleep(for: .milliseconds(100))
            return await source.statusRequests == asked
        }
    }

    @Test func aFailedExportIsExportedAgain() async throws {
        let model = makeModel()
        await source.failNextAction(RemoteRPCError(code: RemoteErrorCodes.internalError, message: "No encoder."))
        model.start(scene: "Scenes/Intro.scene")
        try await finish(model)
        guard case .failed("No encoder.") = model.phase else {
            Issue.record("Expected a failed export, got \(model.phase)")
            return
        }

        model.retry()
        try await finish(model)
        #expect(try delivered(model)?.scene == "Scenes/Intro.scene")
        #expect(await source.startedExports.count == 1)
    }

    // MARK: Videos on the phone

    @Test func theNextDownloadRemovesTheEarlierVideo() async throws {
        let model = makeModel()
        let first = try await export(model)
        await source.holdExports()
        model.start(scene: nil)
        try await eventually("the next export") { [source] in await source.startedExports.count == 2 }
        // Sharing it may still go on.
        #expect(isOnThePhone(first))

        await source.finishExports()
        try await finish(model)
        #expect(!isOnThePhone(first))
        #expect(try delivered(model) != nil)
    }

    /// An iPad can show two projects side by side in two windows.
    @Test func aVideoThatAnotherSheetOffersStays() async throws {
        let model = makeModel(), other = makeModel()
        let offered = try await export(model)
        let earlier = try await export(other)
        let latest = try await export(other)
        #expect(isOnThePhone(offered))
        #expect(!isOnThePhone(earlier))
        #expect(isOnThePhone(latest))
        #expect(try delivered(model) != nil)
    }
}
