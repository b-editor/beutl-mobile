import SwiftUI
import UIKit

/// The picture of the project behind the agent screen, blurred and dimmed: decoration only.
///
/// ``ThumbnailBackdropSource`` gives the project's thumbnail. When the live preview stream lands, a source with its
/// current frame takes its place; the screen only knows this protocol.
@MainActor
protocol AgentBackdropSource: AnyObject {
    /// The picture to show, or nil for the plain background. Read it in a view body; an `@Observable` source makes
    /// the view follow it.
    var image: UIImage? { get }
    /// Fetches the picture at a size that covers `maxSize` pixels on its longest side. Runs while the backdrop is on
    /// screen.
    func run(maxSize: Int) async
}

/// The project's thumbnail (`projects/thumbnail`), from the project list's cache.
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

/// Draws an ``AgentBackdropSource`` across the screen, under the bars.
struct AgentBackdropView: View {
    let source: any AgentBackdropSource
    /// On the preview the picture is the stream itself, so the blurred copy and its dimming give way to black, as in
    /// the concept mock.
    var isCleared = false

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                (isCleared ? Color.black : BeutlTheme.background)
                if !isCleared, let image = source.image {
                    Image(uiImage: image)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: geometry.size.width, height: geometry.size.height)
                        .clipped()
                        .blur(radius: 44, opaque: true)
                        .saturation(1.15)
                        .opacity(0.9)
                        .transition(.opacity)
                }
                // Dim it so text reads on any picture, darkest where the conversation is.
                LinearGradient(
                    colors: [.black.opacity(0.42), .black.opacity(0.58), .black.opacity(0.72)],
                    startPoint: .top, endPoint: .bottom)
                    .opacity(isCleared ? 0 : 1)
            }
            .animation(.easeOut(duration: 0.4), value: source.image)
            .animation(.easeInOut(duration: 0.3), value: isCleared)
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        // The host's thumbnail is at most 480 px wide; the blur hides that.
        .task(id: ObjectIdentifier(source)) { await source.run(maxSize: 480) }
    }
}
