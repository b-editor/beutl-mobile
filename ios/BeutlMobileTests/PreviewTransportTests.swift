import SwiftUI
import Testing
import UIKit
@testable import BeutlMobile

@MainActor
struct PreviewTransportTests {
    private let model = PreviewModel(projectId: "p", source: FakePreviewSource(scenes: [:]))

    /// Full screen has nothing beside the playback buttons. The widths are the room in its panel on an upright iPhone
    /// and in the widest panel, as on an iPad or an iPhone held sideways.
    @Test(arguments: [334.0, 604.0])
    func thePlaybackButtonsAreCentredInFullScreen(width: CGFloat) throws {
        let transport = PreviewTransport(model: model, onFullScreen: nil, showsResolution: false)
        #expect(try playButton(in: transport, width: width).midX == width / 2)
    }

    /// The narrowest pane with everything in one row, then the full preview on iPhones 390, 402 and 440 pt wide.
    @Test(arguments: [360.0, 362.0, 374.0, 412.0])
    func thePlaybackButtonsAreCentredBetweenTheTools(width: CGFloat) throws {
        let transport = PreviewTransport(model: model, onFullScreen: {}, onAnnotate: {})
        #expect(try playButton(in: transport, width: width).midX == width / 2)
    }

    /// The narrowest row leaves each side of the playback buttons 81 pt.
    @Test(arguments: [RemotePlaybackResolution.full, .half, .quarter])
    func theResolutionFitsBesideThePlaybackButtons(resolution: RemotePlaybackResolution) {
        let label = UIHostingController(rootView: PreviewResolutionLabel(resolution: resolution))
        #expect(label.sizeThatFits(in: CGSize(width: 1000, height: 42)).width <= 81)
    }

    /// Where the play button is in a transport of this width.
    private func playButton(in transport: PreviewTransport, width: CGFloat) throws -> CGRect {
        let host = UIHostingController(rootView: transport.frame(width: width))
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: width, height: 200)
        window.rootViewController = host
        window.isHidden = false
        defer { window.isHidden = true }
        window.layoutIfNeeded()

        // Everything the row shows has a layer, and the play button's circle is the only one of 62 pt. An image of the
        // row would need drawing, and came out empty in CI.
        let circle = CGSize(width: 62, height: 62)
        return try #require(host.view.layer.sublayers?.first { $0.frame.size == circle }).frame
    }
}
