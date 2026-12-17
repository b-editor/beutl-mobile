import Foundation
import Testing
import UIKit
@testable import BeutlMobile

@MainActor
struct PreviewFrameAnnotationTests {
    private func image() -> UIImage {
        UIGraphicsImageRenderer(size: CGSize(width: 160, height: 90)).image { context in
            UIColor.systemBlue.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 160, height: 90))
        }
    }

    @Test func capturesTheFrameTimeImageAndRectangleInSceneCoordinates() throws {
        let session = PreviewFrameAnnotation()
        session.start(image: image(), time: 12.5, sceneSize: CGSize(width: 1920, height: 1080))
        session.region = CGRect(x: 0.25, y: 0.5, width: 0.5, height: 0.25)

        let attachment = try #require(session.makeAttachment())
        #expect(attachment.time == 12.5)
        #expect(attachment.rectangle == RemoteFrameRectangle(x: 480, y: 540, width: 960, height: 270))
        let jpeg = try #require(Data(base64Encoded: attachment.jpeg))
        #expect(UIImage(data: jpeg) != nil)
        #expect(session.error == nil)
    }

    @Test func theWholeFrameIsAllowedAndCancelClearsTheSession() throws {
        let session = PreviewFrameAnnotation()
        session.start(image: image(), time: 3, sceneSize: CGSize(width: 640, height: 360))
        let whole = try #require(session.makeAttachment())
        #expect(whole.rectangle == nil)

        session.cancel()
        #expect(!session.isEditing)
        #expect(session.image == nil)
        #expect(session.region == nil)
    }

    @Test func encodesLargeNoisyFramesWithinTheDesktopLimit() throws {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let large = UIGraphicsImageRenderer(size: CGSize(width: 1200, height: 1200), format: format).image { context in
            for y in stride(from: 0, to: 1200, by: 20) {
                for x in stride(from: 0, to: 1200, by: 20) {
                    let hue = CGFloat((x * 31 + y * 17) % 360) / 360
                    UIColor(hue: hue, saturation: 1, brightness: 1, alpha: 1).setFill()
                    context.fill(CGRect(x: x, y: y, width: 20, height: 20))
                }
            }
        }
        let session = PreviewFrameAnnotation()
        session.start(image: large, time: 2, sceneSize: CGSize(width: 1920, height: 1080))

        let attachment = try #require(session.makeAttachment())
        let jpeg = try #require(Data(base64Encoded: attachment.jpeg))
        #expect(jpeg.count <= 64 * 1024)
        #expect(UIImage(data: jpeg) != nil)
    }
}
