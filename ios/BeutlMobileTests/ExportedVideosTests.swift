import Foundation
import Testing
@testable import BeutlMobile

/// Which files of the exported videos' folder go, and when.
struct ExportedVideosTests {
    private let folder = URL.temporaryDirectory.appending(path: "exports-\(UUID().uuidString)")
    private static let unfinished = ".other.mp4.1B9C6D.tmp"

    private func write(_ files: URL...) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for file in files { try Data("video".utf8).write(to: file) }
    }

    private var files: Set<String> {
        Set((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [])
    }

    @Test func removesTheFinishedVideosThatNothingHolds() throws {
        let videos = ExportedVideos(directory: folder)
        defer { videos.removeAll() }
        var held: ExportedVideos.Video? = videos.newVideo()
        let offered = try #require(held?.url), released = videos.newVideo().url
        try write(offered, released, folder.appending(path: Self.unfinished))
        #expect(files == [offered.lastPathComponent, released.lastPathComponent, Self.unfinished])

        videos.removeUnused()
        #expect(files == [offered.lastPathComponent, Self.unfinished])
        held = nil
        #expect(files == [offered.lastPathComponent, Self.unfinished])
        videos.removeUnused()
        #expect(files == [Self.unfinished])
    }

    @Test func theStartOfTheAppRemovesUnfinishedDownloadsToo() throws {
        let videos = ExportedVideos(directory: folder)
        try write(videos.newVideo().url, folder.appending(path: Self.unfinished))
        videos.removeAll()
        #expect(files.isEmpty)
        // As at the first launch, when there is no folder.
        videos.removeAll()
        videos.removeUnused()
    }
}
