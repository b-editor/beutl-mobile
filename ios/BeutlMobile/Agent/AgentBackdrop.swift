import SwiftUI
import UIKit

/// The picture of the project: blurred and dimmed behind the agent screen, and the stand-in for the stream on the
/// preview until the video arrives. Decoration only.
///
/// ``AgentBackdropView`` takes the live preview frame while the stream is running and the project's thumbnail as
/// its fallback (`projects/thumbnail`), so the picture behind the agent is the project's edited frame and stays the
/// same picture as it sharpens into the preview.
@MainActor
protocol AgentBackdropSource: AnyObject {
    /// The picture to show, or nil for the plain background. Read it in a view body; an `@Observable` source makes
    /// the view follow it.
    var image: UIImage? { get }
    /// Fetches the picture at a size that covers `maxSize` pixels on its longest side. Runs while the backdrop is on
    /// screen.
    func run(maxSize: Int) async
}

/// The project's thumbnail (`projects/thumbnail`), from the project list's cache: the backdrop until the preview
/// stream sends its first frame.
@MainActor
final class ThumbnailBackdropSource: AgentBackdropSource {
    private let thumbnails: ThumbnailCache
    private let projectId: String
    private let version: String?

    init(thumbnails: ThumbnailCache, projectId: String, version: String?) {
        self.thumbnails = thumbnails
        self.projectId = projectId
        self.version = version
    }

    var image: UIImage? { thumbnails.image(for: projectId) }

    func run(maxSize: Int) async {
        await thumbnails.load(id: projectId, version: version, maxSize: maxSize)
    }
}

/// Draws an ``AgentBackdropSource`` as the shared picture of the agent ⇄ preview transition, across the screen and
/// under the bars: blurred behind the agent and dimmed by the scrim, sharp at the player's frame on the preview. See
/// ``ProjectSwitchTransition``.
struct AgentBackdropView: View {
    let source: any AgentBackdropSource
    /// The preview stream's latest frame, preferred over the source's thumbnail while the stream is running.
    var liveImage: UIImage?
    /// 0 on the agent, 1 on the preview.
    var progress: Double = 0
    /// The player's frame in global coordinates, or nil while it is not known: the picture then covers the screen.
    var player: CGRect?
    var reduceMotion = false

    private var picture: UIImage? { liveImage ?? source.image }

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            let origin = geometry.frame(in: .global).origin
            let player = player?.offsetBy(dx: -origin.x, dy: -origin.y) ?? CGRect(origin: .zero, size: size)
            let values = ProjectSwitchTransition.values(
                progress: progress, size: size, player: player, reduceMotion: reduceMotion)
            ZStack(alignment: .topLeading) {
                // Black on the preview, as in the concept mock: the picture is the stream there.
                Color.black
                BeutlTheme.background.opacity(values.scrimOpacity)
                if let image = picture {
                    ForEach(values.frames.indices, id: \.self) { index in
                        let frame = values.frames[index]
                        Image(uiImage: image)
                            .resizable()
                            .aspectRatio(contentMode: .fill)
                            .frame(width: player.width, height: player.height)
                            .clipShape(RoundedRectangle(cornerRadius: frame.cornerRadius, style: .continuous))
                            // Not opaque: the edges soften as the mock's CSS blur does, with no hard edge mid-swipe.
                            .blur(radius: frame.blur)
                            .saturation(frame.saturation)
                            .scaleEffect(frame.scale)
                            .offset(x: player.minX + frame.offset.width, y: player.minY + frame.offset.height)
                            .opacity(frame.opacity)
                    }
                    .transition(.opacity)
                }
                // Dim it so text reads on any picture, darkest where the conversation is.
                LinearGradient(
                    colors: [.black.opacity(0.42), .black.opacity(0.58), .black.opacity(0.72)],
                    startPoint: .top, endPoint: .bottom)
                    .opacity(values.scrimOpacity)
            }
            .frame(width: size.width, height: size.height, alignment: .topLeading)
            .clipped()
            .animation(.easeOut(duration: 0.4), value: picture)
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        // The host's thumbnail is at most 480 px wide; the blur hides that. The live frame replaces it as a fallback.
        .task(id: ObjectIdentifier(source)) { await source.run(maxSize: 480) }
    }
}
