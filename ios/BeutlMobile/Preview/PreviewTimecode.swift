import Foundation

/// A scene's frame rate, from the desktop's fraction such as "30000/1001".
struct PreviewFrameRate: Equatable, Sendable {
    let numerator: Int
    let denominator: Int

    /// 30 frames a second when the text cannot be read.
    init(_ text: String) {
        let parts = text.split(separator: "/", maxSplits: 1).map { Int($0.trimmingCharacters(in: .whitespaces)) }
        let numerator = parts.first.flatMap(\.self) ?? 0
        let denominator = parts.count > 1 ? parts[1] ?? 0 : 1
        if numerator > 0, denominator > 0 {
            self.numerator = numerator
            self.denominator = denominator
        } else {
            self.numerator = 30
            self.denominator = 1
        }
    }

    var framesPerSecond: Double { Double(numerator) / Double(denominator) }

    /// Whole frames per second, for the frame field of a timecode: 30 for 29.97.
    var timecodeBase: Int { max(1, Int(framesPerSecond.rounded())) }

    /// The frame at or before a time.
    func frame(at seconds: Double) -> Int {
        // A little slack, so a position the desktop computed for a frame does not land on the one before it.
        max(0, Int((seconds * framesPerSecond + 1e-6).rounded(.down)))
    }

    func time(ofFrame frame: Int) -> Double {
        Double(frame) / framesPerSecond
    }

    /// The time of a scene's last frame, where playback stops.
    func lastFrameTime(duration: Double) -> Double {
        let frames = Int((duration * framesPerSecond - 1e-6).rounded(.up))
        return time(ofFrame: max(0, frames - 1))
    }

    /// "29.97 fps", "30 fps".
    var label: String {
        let value = framesPerSecond
        let text = value == value.rounded() ? String(Int(value)) : String(format: "%.2f", value)
        return String(localized: "\(text) fps")
    }
}

/// Formats playhead positions as the desktop's timeline does: hours, minutes, seconds and the frame in the second.
enum PreviewTimecode {
    /// "00:01:23:12". The hours are left out when `showsHours` is false: "01:23:12".
    static func format(_ seconds: Double, rate: PreviewFrameRate, showsHours: Bool) -> String {
        let frame = rate.frame(at: max(0, seconds))
        // Whole seconds from the frame number, so a timecode never shows a frame past the base.
        let base = rate.timecodeBase
        let wholeSeconds = Int((rate.time(ofFrame: frame) + 1e-6).rounded(.down))
        let frameInSecond = min(base - 1, max(0, frame - Int((Double(wholeSeconds) * rate.framesPerSecond).rounded(.up))))
        let hours = wholeSeconds / 3600, minutes = (wholeSeconds / 60) % 60, secs = wholeSeconds % 60
        return showsHours
            ? String(format: "%02d:%02d:%02d:%02d", hours, minutes, secs, frameInSecond)
            : String(format: "%02d:%02d:%02d", minutes + hours * 60, secs, frameInSecond)
    }

    /// Whether a scene of this length needs the hours field.
    static func showsHours(duration: Double) -> Bool { duration >= 3600 }

    /// "0:12", "12:04", or "1:02:05" with the hours: whole seconds, for compact readouts such as the stage's.
    static func clock(_ seconds: Double, showsHours: Bool) -> String {
        let total = seconds.isFinite ? max(0, Int(seconds.rounded(.down))) : 0
        let hours = total / 3600, minutes = (total / 60) % 60, secs = total % 60
        return showsHours
            ? String(format: "%d:%02d:%02d", hours, minutes, secs)
            : String(format: "%d:%02d", minutes + hours * 60, secs)
    }
}
