import Foundation
import Testing
@testable import BeutlMobile

/// Exporting a scene from the phone, over the fake source: what Try Again repeats after each kind of failure.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct AgentExportModelTests {
    private let source = FakeAgentSource()

    private func makeModel() -> AgentExportModel {
        AgentExportModel(projectId: "p", source: source)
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
        guard case .completed(let export, let url) = model.phase else { return nil }
        #expect(try String(contentsOf: url, encoding: .utf8) == "fake exported video")
        try FileManager.default.removeItem(at: url)
        return export
    }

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
        let model = AgentExportModel(projectId: "p", source: source, pollInterval: .milliseconds(5))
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
}
