import SwiftUI
import Testing
import UIKit
@testable import BeutlMobile

@MainActor
struct PreviewTransportTests {
    /// Full screen has nothing beside the playback buttons. The widths are the room in its panel on an upright iPhone
    /// and in the widest panel, as on an iPad or an iPhone held sideways.
    @Test(arguments: [334.0, 604.0])
    func thePlaybackButtonsAreCentredInFullScreen(width: CGFloat) throws {
        let model = PreviewModel(projectId: "p", source: FakePreviewSource(scenes: [:]))
        let transport = PreviewTransport(model: model, onFullScreen: nil, showsResolution: false)
        let host = UIHostingController(rootView: transport.frame(width: width))
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: width, height: 200)
        window.rootViewController = host
        window.isHidden = false
        defer { window.isHidden = true }
        window.layoutIfNeeded()

        // Everything the row shows has a layer. An image of the row would need drawing, and came out empty in CI.
        let buttons = try #require(host.view.layer.sublayers).reduce(CGRect.null) { $0.union($1.frame) }
        #expect(buttons.width < width)
        #expect(abs(buttons.midX - width / 2) < 0.5, "The buttons are at \(buttons.minX)...\(buttons.maxX).")
    }
}
