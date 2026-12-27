import AVFoundation
import SwiftUI

/// The video an export in the demo ends with: the first seconds of the picture the preview shows, drawn on the phone.
@MainActor
enum DemoVideo {
    nonisolated static let frameCount = 90
    private static let frameRate = PreviewFrameRate("30/1")

    /// Writes an MP4 with the shape of a `width` × `height` scene, its longer side 1280 pixels.
    static func write(to url: URL, picture: PreviewPicture, width: Int, height: Int) async throws {
        let scale = 1280 / Double(max(width, height, 1))
        // The encoder takes even sizes only.
        let size = CVImageSize(
            width: Int(Double(width) * scale / 2) * 2, height: Int(Double(height) * scale / 2) * 2)
        let (hue, title) = if case .pattern(let hue, let title) = picture { (hue, title) } else { (0.6, "") }

        try? FileManager.default.removeItem(at: url)
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: size.width, AVVideoHeightKey: size.height,
        ])
        let attributes = CVPixelBufferCreationAttributes(
            pixelFormatType: CVPixelFormatType(rawValue: kCVPixelFormatType_32BGRA), size: size)
        let receiver = writer.inputPixelBufferReceiver(for: input, pixelBufferAttributes: attributes)
        try writer.start()
        writer.startSession(atSourceTime: .zero)
        do {
            for frame in 0..<frameCount {
                try Task.checkCancellation()
                let buffer = try CVMutablePixelBuffer(attributes)
                draw(
                    PreviewPatternFrame(
                        hue: hue, title: title, time: frameRate.time(ofFrame: frame),
                        duration: frameRate.time(ofFrame: frameCount), frameRate: frameRate),
                    size: size, into: buffer)
                try await receiver.append(
                    CVReadOnlyPixelBuffer(buffer), with: CMTime(value: CMTimeValue(frame), timescale: 30))
            }
        } catch {
            writer.cancelWriting()
            try? FileManager.default.removeItem(at: url)
            throw error
        }
        receiver.finish()
        await writer.finishWriting()
        if let error = writer.error { throw error }
    }

    private static func draw(_ frame: PreviewPatternFrame, size: CVImageSize, into buffer: borrowing CVMutablePixelBuffer) {
        let renderer = ImageRenderer(
            content: frame.frame(width: CGFloat(size.width), height: CGFloat(size.height)))
        renderer.scale = 1
        guard let image = renderer.cgImage else { return }
        buffer.withUnsafeBuffer { pixels in
            CVPixelBufferLockBaseAddress(pixels, [])
            defer { CVPixelBufferUnlockBaseAddress(pixels, []) }
            let context = CGContext(
                data: CVPixelBufferGetBaseAddress(pixels), width: size.width, height: size.height,
                bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(pixels),
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue)
            context?.draw(image, in: CGRect(x: 0, y: 0, width: size.width, height: size.height))
        }
    }
}
