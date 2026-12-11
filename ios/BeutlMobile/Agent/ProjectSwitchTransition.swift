import CoreGraphics
import SwiftUI

/// The transition between a project's agent and its preview, as the concept mock draws it: everything follows one
/// progress value, 0 on the agent and 1 on the preview.
///
/// One picture layer, the frame, is shared by both screens. At 0 it covers the screen, centred, blurred and more
/// saturated, under the dimming scrim; at 1 it sits sharp at the player's frame. The agent slides out to the left and
/// fades partly; the preview's controls slide in from the right and fade in. The live video takes over from the
/// picture near the end. With Reduce Motion nothing slides: the two ends cross-fade.
enum ProjectSwitchTransition {
    /// A release faster than this, in points per second (0.4 pt/ms), goes the way it was flung.
    static let flickVelocity: CGFloat = 400
    /// The settle's length, in seconds.
    static let duration = 0.42
    /// The settle: the mock's `cubic-bezier(.2, .8, .2, 1)`.
    static let animation = Animation.timingCurve(0.2, 0.8, 0.2, 1, duration: duration)
    /// The picture's blur at 0, in points before it is scaled.
    static let maxBlur: CGFloat = 9
    /// The progress past which the live video fades in over the picture.
    static let liveThreshold = 0.9
    /// The player's corner radius, which the picture takes on as it lands.
    static let playerCornerRadius: CGFloat = 14

    /// The progress a drag has reached: `base` moved by the drag's share of the width, leftwards towards the preview.
    static func progress(from base: Double, translation: CGFloat, width: CGFloat) -> Double {
        guard width > 0 else { return base }
        return min(1, max(0, base - Double(translation / width)))
    }

    /// Where a released drag settles: the way it was flung when fast enough, else the nearer end.
    ///
    /// - Parameter velocity: The finger's horizontal velocity, in points per second; negative is leftwards.
    static func settledMode(progress: Double, velocity: CGFloat) -> ProjectMode {
        if velocity < -flickVelocity { return .preview }
        if velocity > flickVelocity { return .agent }
        return progress > 0.5 ? .preview : .agent
    }

    /// The progress a screen sits at.
    static func progress(of mode: ProjectMode) -> Double { mode == .preview ? 1 : 0 }

    /// How one copy of the picture is drawn: laid out at the player's frame, then blurred, scaled about its centre and
    /// moved.
    struct FramePlacement: Equatable {
        var scale: CGFloat
        var offset: CGSize
        var blur: CGFloat
        var saturation: Double
        var cornerRadius: CGFloat
        var opacity: Double
    }

    /// Everything the screen draws at one progress.
    struct Values: Equatable {
        /// The picture's copies, bottom first: one that moves, or with Reduce Motion the two ends cross-fading.
        var frames: [FramePlacement]
        var scrimOpacity: Double
        var agentOffset: CGFloat
        var agentOpacity: Double
        var previewOffset: CGFloat
        var previewOpacity: Double
        /// The live video's opacity over the picture.
        var liveOpacity: Double
    }

    /// The values at `progress` on a screen of `size`, with the player at `player` in the same coordinates.
    static func values(progress: Double, size: CGSize, player: CGRect, reduceMotion: Bool = false) -> Values {
        let p = min(1, max(0, progress))
        let live = min(1, max(0, (p - liveThreshold) / (1 - liveThreshold)))
        if reduceMotion {
            return Values(
                frames: [placement(at: 0, size: size, player: player, opacity: 1 - p),
                         placement(at: 1, size: size, player: player, opacity: p)],
                scrimOpacity: 1 - p,
                agentOffset: 0, agentOpacity: 1 - p,
                previewOffset: 0, previewOpacity: p,
                liveOpacity: live)
        }
        return Values(
            frames: [placement(at: p, size: size, player: player, opacity: 1)],
            scrimOpacity: 1 - p,
            agentOffset: -size.width * p, agentOpacity: 1 - 0.6 * p,
            previewOffset: size.width * (1 - p), previewOpacity: 0.4 + 0.6 * p,
            liveOpacity: live)
    }

    /// The picture at `p`: at 0 scaled to cover the screen and centred on it, at 1 at the player's frame.
    static func placement(at p: Double, size: CGSize, player: CGRect, opacity: Double) -> FramePlacement {
        let t = CGFloat(p)
        let cover = player.width > 0 && player.height > 0
            ? max(size.width / player.width, size.height / player.height) : 1
        return FramePlacement(
            scale: cover + (1 - cover) * t,
            offset: CGSize(width: (size.width / 2 - player.midX) * (1 - t),
                           height: (size.height / 2 - player.midY) * (1 - t)),
            blur: maxBlur * (1 - t),
            saturation: 1.25 - 0.25 * p,
            cornerRadius: playerCornerRadius * t,
            opacity: opacity)
    }
}
