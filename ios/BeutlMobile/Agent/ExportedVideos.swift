import Foundation
import Synchronization

/// The exported videos in the phone's temporary folder, which iOS empties only now and then.
///
/// A video is not removed as soon as nothing offers it any more, since sharing it can go on after the export sheet has
/// closed. It goes when the next one is downloaded, or when the app starts again.
final class ExportedVideos: Sendable {
    /// The video of one export. Its file stays for as long as something holds this, as the project's screen does until
    /// it closes or the scene is exported again.
    final class Video: Sendable {
        let url: URL

        fileprivate init(url: URL) {
            self.url = url
        }
    }

    private struct Held {
        weak var video: Video?
    }

    static let shared = ExportedVideos(
        directory: FileManager.default.temporaryDirectory.appending(path: "beutl-exports", directoryHint: .isDirectory))

    private let directory: URL
    private let held = Mutex<[Held]>([])

    init(directory: URL) {
        self.directory = directory
    }

    /// Where the next video goes. Hold it from the start of the download. The phone chooses the name: an ID from the
    /// desktop could lead out of the folder.
    func newVideo() -> Video {
        let video = Video(url: directory.appending(path: "\(UUID().uuidString).mp4", directoryHint: .notDirectory))
        held.withLock { $0.append(Held(video: video)) }
        return video
    }

    /// Removes the videos that nothing holds, to make room for the next one. The unfinished file of a download, which
    /// may belong to another project, has another extension and stays.
    func removeUnused() {
        let used = held.withLock { held in
            held.removeAll { $0.video == nil }
            return Set(held.compactMap { $0.video?.url.lastPathComponent })
        }
        let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        for file in files ?? [] where file.pathExtension == "mp4" && !used.contains(file.lastPathComponent) {
            try? FileManager.default.removeItem(at: file)
        }
    }

    /// Removes everything, unfinished downloads included: for the start of the app, when none is on its way.
    func removeAll() {
        try? FileManager.default.removeItem(at: directory)
    }
}
