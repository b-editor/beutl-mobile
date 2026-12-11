import Foundation
import Observation
import UIKit

/// Project thumbnails fetched with `projects/thumbnail`, kept per project by version.
///
/// A picture is fetched again only when the project's thumbnail version changes or a
/// row needs it larger than the one held. While a new version loads, the old picture
/// stays on screen.
@MainActor
@Observable
final class ThumbnailCache {
    struct Entry {
        let version: String
        let image: UIImage
        /// The `maxSize` it was fetched with.
        let maxSize: Int
        /// The host sent less than asked for: it has nothing larger.
        let isLargest: Bool

        func covers(_ size: Int) -> Bool { isLargest || maxSize >= size }
    }

    private let source: any ProjectListSource
    private(set) var entries: [String: Entry] = [:]
    @ObservationIgnored private var inFlight: Set<String> = []

    init(source: any ProjectListSource) {
        self.source = source
    }

    /// The picture held for a project, of whatever version.
    func image(for id: String) -> UIImage? {
        entries[id]?.image
    }

    /// Fetches the project's thumbnail unless the one held is this version and at least
    /// `maxSize` pixels on its longest side.
    func load(id: String, version: String?, maxSize: Int) async {
        guard let version, maxSize > 0 else { return }
        let held = entries[id]
        if let held, held.version == version, held.covers(maxSize) { return }
        let key = "\(id)\n\(version)\n\(maxSize)"
        guard inFlight.insert(key).inserted else { return }
        defer { inFlight.remove(key) }

        // Passing the version held makes the host skip the picture while it is
        // current, so pass it only when that picture is large enough.
        let known = held.flatMap { $0.covers(maxSize) ? $0.version : nil }
        guard let result = try? await source.thumbnail(id: id, maxSize: maxSize, version: known) else { return }
        guard let jpeg = result.jpeg,
              let data = Data(base64Encoded: jpeg),
              let image = UIImage(data: data) else { return }
        if let current = entries[id], current.version == result.version, current.maxSize >= maxSize {
            return
        }
        entries[id] = Entry(
            version: result.version,
            image: image,
            maxSize: maxSize,
            isLargest: max(result.width, result.height) < maxSize)
    }

    /// Forgets a project that left the list.
    func remove(_ id: String) {
        entries[id] = nil
    }
}
