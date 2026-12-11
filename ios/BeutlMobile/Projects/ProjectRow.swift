import Foundation

/// What a row shows for a project, worked out from a ``RemoteProject``.
struct ProjectRow: Identifiable, Hashable, Sendable {
    enum Badge: Hashable, Sendable {
        case working
        case needsApproval
        case idle
    }

    let project: RemoteProject

    var id: String { project.id }
    var name: String { project.name }
    var isMissing: Bool { project.isMissing }
    var isOpenOnDesktop: Bool { project.isOpen }
    var threadCount: Int { project.threadCount }
    var unreadThreadCount: Int { project.unreadThreadCount }
    var thumbnailVersion: String? { project.thumbnailVersion }

    var badge: Badge {
        switch project.agentState {
        case .working: .working
        case .needsApproval: .needsApproval
        case .idle: .idle
        }
    }

    /// The agent is working or waiting for the user, so the row goes on top.
    var isActive: Bool { badge != .idle }

    var lastEdited: Date? { project.lastEditedAt.flatMap(Self.parseDate) }

    /// "1920×1080", or nil without a scene.
    var resolution: String? {
        project.scene.map { "\($0.width)×\($0.height)" }
    }

    /// "29.97 fps", or nil without a scene or a readable rate.
    var frameRate: String? {
        guard let rate = project.scene.flatMap({ Self.parseFrameRate($0.frameRate) }) else { return nil }
        let rounded = (rate * 100).rounded() / 100
        let text = rounded == rounded.rounded()
            ? String(Int(rounded))
            : rounded.formatted(.number.precision(.fractionLength(0...2)).locale(Locale(identifier: "en_US_POSIX")))
        return "\(text) fps"
    }

    /// "1:23" or "1:02:05", or nil without a scene.
    var length: String? {
        guard let seconds = project.scene?.duration, seconds.isFinite, seconds >= 0 else { return nil }
        let total = Int(seconds.rounded(.down))
        let (h, m, s) = (total / 3600, total / 60 % 60, total % 60)
        return h > 0
            ? String(format: "%d:%02d:%02d", h, m, s)
            : String(format: "%d:%02d", m, s)
    }

    /// "30000/1001" or "30" as frames per second.
    static func parseFrameRate(_ text: String) -> Double? {
        let parts = text.split(separator: "/", omittingEmptySubsequences: false)
        switch parts.count {
        case 1:
            return Double(parts[0]).flatMap { $0 > 0 ? $0 : nil }
        case 2:
            guard let numerator = Double(parts[0]), let denominator = Double(parts[1]), denominator > 0,
                  numerator > 0 else { return nil }
            return numerator / denominator
        default:
            return nil
        }
    }

    /// An ISO 8601 time as .NET writes a `DateTimeOffset`: up to seven fractional digits
    /// ("2026-12-11T09:30:00.1234567+00:00"), or none.
    static func parseDate(_ text: String) -> Date? {
        guard let match = text.wholeMatch(of: /(.+T\d{2}:\d{2}:\d{2})(\.\d+)?(Z|[+-]\d{2}:\d{2})/) else {
            return nil
        }
        let (_, base, fraction, zone) = match.output
        guard let date = try? Date(String(base + zone), strategy: .iso8601) else { return nil }
        return date.addingTimeInterval(fraction.flatMap { Double("0" + $0) } ?? 0)
    }
}
