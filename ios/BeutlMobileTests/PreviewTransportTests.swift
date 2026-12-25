import SwiftUI
import Testing
@testable import BeutlMobile

@MainActor
struct PreviewTransportTests {
    /// Full screen has nothing beside the playback buttons. The widths are the room in its panel on an upright iPhone
    /// and in the widest panel, as on an iPad or an iPhone held sideways.
    @Test(arguments: [334, 604])
    func thePlaybackButtonsAreCentredInFullScreen(width: Int) throws {
        let model = PreviewModel(projectId: "p", source: FakePreviewSource(scenes: [:]))
        let transport = PreviewTransport(model: model, onFullScreen: nil, showsResolution: false)
        let image = try #require(ImageRenderer(content: transport.frame(width: CGFloat(width))).cgImage)
        let drawn = try drawnColumns(of: image)
        let leadingRoom = drawn.lowerBound, trailingRoom = image.width - 1 - drawn.upperBound
        #expect(abs(leadingRoom - trailingRoom) <= 1, "\(leadingRoom) pt before the buttons, \(trailingRoom) after")
    }

    /// The columns of pixels from the first to the last that something is drawn in.
    private func drawnColumns(of image: CGImage) throws -> ClosedRange<Int> {
        let context = try #require(CGContext(
            data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let alpha = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        let columns = (0..<image.width).filter { x in
            (0..<image.height).contains { y in alpha[y * context.bytesPerRow + x] > 25 }
        }
        return try #require(columns.first)...#require(columns.last)
    }
}
