import Foundation
import Testing
@testable import BeutlMobile

/// Which files of the exported videos' folder go, and when.
struct ExportedVideosTests {
    private let folder = URL.temporaryDirectory.appending(path: "exports-\(UUID().uuidString)")
    private static let unfinished = ".other.mp4.1B9C6D.tmp"

    /// Puts the finished videos of two exports and an unfinished download in the folder.
    private func fill() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for name in ["one.mp4", "two.mp4", Self.unfinished] {
            try Data("video".utf8).write(to: folder.appending(path: name))
        }
    }

    private var files: Set<String> {
        Set((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [])
    }

    @Test func removesTheFinishedVideosThatNothingHolds() throws {
        let videos = ExportedVideos(directory: folder)
        defer { videos.removeAll() }
        try fill()
        var one: ExportedVideos.Video? = videos.video(exportId: "one")
        #expect(one?.url.lastPathComponent == "one.mp4")
        _ = videos.video(exportId: "two")

        videos.removeUnused()
        #expect(files == ["one.mp4", Self.unfinished])
        one = nil
        #expect(files == ["one.mp4", Self.unfinished])
        videos.removeUnused()
        #expect(files == [Self.unfinished])
    }

    @Test func theStartOfTheAppRemovesUnfinishedDownloadsToo() throws {
        try fill()
        let videos = ExportedVideos(directory: folder)
        videos.removeAll()
        #expect(files.isEmpty)
        // As at the first launch, when there is no folder.
        videos.removeAll()
        videos.removeUnused()
    }
}
