import SwiftUI
import UIKit

/// The picture of the project before its stream draws: the stage's stand-in, and the light of the project's screen.
///
/// The project screen prefers the stream's latest frame and falls back to the project's thumbnail
/// (`projects/thumbnail`), so the stage and the light behind it show the edited picture from the first moment.
@MainActor
protocol AgentBackdropSource: AnyObject {
    /// The picture to show, or nil for the plain background. Read it in a view body; an `@Observable` source makes
    /// the view follow it.
    var image: UIImage? { get }
    /// Fetches the picture at a size that covers `maxSize` pixels on its longest side. Runs while the backdrop is on
    /// screen.
    func run(maxSize: Int) async
}

/// The project's thumbnail (`projects/thumbnail`), from the project list's cache: the stage's picture until the
/// preview stream sends its first frame.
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

/// The project's colours as light at the top of its screen: its picture, heavily blurred, fading into the background
/// a little below the stage. Every project's screen takes on its own mood this way, with nothing behind the text but
/// the plain background. Decoration only.
struct AmbientBackdrop: View {
    let source: any AgentBackdropSource
    /// The stream's latest frame, preferred over the thumbnail.
    var liveImage: UIImage?
    /// How far down the light reaches, as a share of the height.
    var reach: CGFloat = 0.62

    private var picture: UIImage? { liveImage ?? source.image }

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .top) {
                BeutlTheme.background
                if let picture {
                    Image(uiImage: picture)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: geometry.size.width, height: geometry.size.height * reach)
                        .clipped()
                        .blur(radius: 70, opaque: true)
                        .saturation(1.5)
                        .opacity(0.5)
                        .mask {
                            LinearGradient(
                                stops: [
                                    .init(color: .black, location: 0),
                                    .init(color: .black.opacity(0.6), location: 0.45),
                                    .init(color: .clear, location: 1),
                                ],
                                startPoint: .top, endPoint: .bottom)
                        }
                        .transition(.opacity)
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height, alignment: .top)
            .animation(.easeOut(duration: 0.6), value: picture)
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        // The host's thumbnail is at most 480 px wide; the blur hides that.
        .task(id: ObjectIdentifier(source)) { await source.run(maxSize: 480) }
    }
}
