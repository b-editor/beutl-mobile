import Foundation
import Observation
import SwiftUI
import UIKit

/// The frame captured from the preview for an instruction, and the rectangle the user marks on it.
@MainActor
@Observable
final class PreviewFrameAnnotation {
    var image: UIImage?
    var time: Double = 0
    /// The marked region in the frame, normalised to `0...1` so it survives layout changes.
    var region: CGRect?
    var sceneSize: CGSize = .zero
    var isEditing = false
    var error: String?

    var aspectRatio: CGFloat {
        guard let image, image.size.height > 0 else { return 16 / 9 }
        return image.size.width / image.size.height
    }

    func start(image: UIImage, time: Double, sceneSize: CGSize) {
        self.image = image
        self.time = max(0, time)
        self.sceneSize = sceneSize
        region = nil
        error = nil
        isEditing = true
    }

    func cancel() {
        isEditing = false
        image = nil
        region = nil
        error = nil
    }

    func clearRegion() {
        region = nil
    }

    /// Builds the protocol attachment: a base64 JPEG, the scene time, and the rectangle in scene pixels.
    func makeAttachment() -> RemoteFrameAttachment? {
        guard let image,
              let data = Self.encodeJpeg(image),
              !data.isEmpty else {
            error = String(localized: "The frame could not be captured.")
            return nil
        }
        let size = sceneSize.width > 0 && sceneSize.height > 0 ? sceneSize : image.size
        let rectangle = region.map { region in
            RemoteFrameRectangle(
                x: Double(region.minX) * Double(size.width),
                y: Double(region.minY) * Double(size.height),
                width: Double(region.width) * Double(size.width),
                height: Double(region.height) * Double(size.height))
        }
        error = nil
        return RemoteFrameAttachment(time: time, jpeg: data.base64EncodedString(), rectangle: rectangle)
    }

    // Keeps the decoded JPEG within the desktop's 64 KiB limit, leaving room for base64 and text in one message.
    private static func encodeJpeg(_ image: UIImage) -> Data? {
        let maxBytes = 64 * 1024
        for quality in [0.8, 0.7, 0.6, 0.5, 0.4, 0.3, 0.2] {
            if let data = image.jpegData(compressionQuality: quality), data.count <= maxBytes {
                return data
            }
        }
        let longest = max(image.size.width, image.size.height)
        guard longest > 0 else { return nil }
        let scale = min(1, 480 / longest)
        let target = CGSize(
            width: max(1, (image.size.width * scale).rounded()),
            height: max(1, (image.size.height * scale).rounded()))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let resized = UIGraphicsImageRenderer(size: target, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: target))
        }
        for quality in [0.7, 0.5, 0.3, 0.2] {
            if let data = resized.jpegData(compressionQuality: quality), data.count <= maxBytes {
                return data
            }
        }
        return nil
    }
}

/// Draws a rectangle over the frozen frame. Dragging outside an existing mark replaces it; Clear removes it.
struct FrameRegionEditor: View {
    @Bindable var annotation: PreviewFrameAnnotation

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            ZStack {
                if let mark = rect(in: size) {
                    Rectangle()
                        .fill(Color.black.opacity(0.28))
                        .overlay(alignment: .topLeading) {
                            Rectangle()
                                .fill(Color.black.opacity(0.28))
                                .frame(width: size.width, height: max(0, mark.minY))
                        }
                        .overlay(alignment: .topLeading) {
                            Rectangle()
                                .fill(Color.black.opacity(0.28))
                                .frame(width: size.width, height: max(0, size.height - mark.maxY))
                                .offset(y: mark.maxY)
                        }
                    Rectangle()
                        .stroke(BeutlTheme.accent, lineWidth: 2)
                        .frame(width: mark.width, height: mark.height)
                        .position(x: mark.midX, y: mark.midY)
                        .shadow(color: .black.opacity(0.4), radius: 2)
                    ForEach(corners(mark), id: \.self) { point in
                        Circle()
                            .fill(BeutlTheme.accent)
                            .frame(width: 12, height: 12)
                            .overlay(Circle().stroke(.white, lineWidth: 2))
                            .position(point)
                    }
                }
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 4)
                    .onChanged { value in
                        let start = normalised(value.startLocation, in: size)
                        let end = normalised(value.location, in: size)
                        let candidate = CGRect(
                            x: min(start.x, end.x), y: min(start.y, end.y),
                            width: abs(end.x - start.x), height: abs(end.y - start.y))
                        if candidate.width >= 0.04 && candidate.height >= 0.04 {
                            annotation.region = candidate
                        }
                    })
        }
        .accessibilityElement()
        .accessibilityLabel("Marked area")
        .accessibilityValue(regionDescription)
    }

    private func rect(in size: CGSize) -> CGRect? {
        guard let region = annotation.region else { return nil }
        return CGRect(
            x: region.minX * size.width, y: region.minY * size.height,
            width: region.width * size.width, height: region.height * size.height)
    }

    private func corners(_ rect: CGRect) -> [CGPoint] {
        [
            CGPoint(x: rect.minX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.minY),
            CGPoint(x: rect.minX, y: rect.maxY), CGPoint(x: rect.maxX, y: rect.maxY),
        ]
    }

    private func normalised(_ point: CGPoint, in size: CGSize) -> CGPoint {
        CGPoint(
            x: min(max(0, point.x / max(size.width, 1)), 1),
            y: min(max(0, point.y / max(size.height, 1)), 1))
    }

    private var regionDescription: String {
        guard let region = annotation.region else { return String(localized: "No area marked") }
        return "\(Int((region.minX * 100).rounded()))%, \(Int((region.minY * 100).rounded()))%, "
            + "\(Int((region.width * 100).rounded()))% × \(Int((region.height * 100).rounded()))%"
    }
}

/// The preview pane while annotating: frozen frame, rectangle editor, and Cancel/Clear/Done.
struct PreviewFrameAnnotationEditor: View {
    @Bindable var annotation: PreviewFrameAnnotation
    let onDone: (RemoteFrameAttachment?) -> Void

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 8) {
                Button("Cancel", systemImage: "xmark") { annotation.cancel() }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.glass)
                    .buttonBorderShape(.circle)
                    .controlSize(.large)
                    .accessibilityLabel("Cancel annotation")
                Spacer()
                Text("Frame at \(annotation.time.formatted(.number.precision(.fractionLength(0...2)))) s")
                    .font(.footnote.weight(.semibold).monospacedDigit())
                Spacer()
                Button("Clear", systemImage: "trash") { annotation.clearRegion() }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.glass)
                    .buttonBorderShape(.circle)
                    .controlSize(.large)
                    .disabled(annotation.region == nil)
                    .accessibilityLabel("Clear marked area")
                Button("Done", systemImage: "checkmark") { onDone(annotation.makeAttachment()) }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.glassProminent)
                    .buttonBorderShape(.circle)
                    .controlSize(.large)
                    .accessibilityLabel("Attach frame")
            }
            if let error = annotation.error {
                StatusCapsule(text: error, symbol: "exclamationmark.circle", tint: BeutlTheme.missing)
            }
            if let image = annotation.image {
                Image(uiImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .overlay { FrameRegionEditor(annotation: annotation) }
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(BeutlTheme.border))
            }
            Text("Drag on the frame to mark the area to change.")
                .font(.footnote)
                .foregroundStyle(AgentPalette.muted)
        }
        .frame(maxWidth: .infinity)
    }
}

/// The attachment chip over a composer: the captured frame, its time and the marked area.
struct FrameAttachmentChip: View {
    let frame: RemoteFrameAttachment
    var dismiss: (() -> Void)?

    var body: some View {
        HStack(spacing: 10) {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: 64, height: 36)
                    .clipShape(.rect(cornerRadius: 6, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(BeutlTheme.border))
            } else {
                Image(systemName: "photo")
                    .frame(width: 64, height: 36)
                    .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 6))
            }
            VStack(alignment: .leading, spacing: 2) {
                Text("Frame at \(frame.time.formatted(.number.precision(.fractionLength(0...2)))) s")
                    .font(.footnote.weight(.semibold))
                if let rectangle = frame.rectangle {
                    Text("Area \(Int(rectangle.x.rounded())), \(Int(rectangle.y.rounded())) · "
                        + "\(Int(rectangle.width.rounded())) × \(Int(rectangle.height.rounded()))")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(AgentPalette.muted)
                }
            }
            Spacer(minLength: 0)
            if let dismiss {
                Button("Remove frame", systemImage: "xmark", action: dismiss)
                    .labelStyle(.iconOnly)
                    .buttonStyle(.glass)
                    .buttonBorderShape(.circle)
                    .controlSize(.small)
                    .accessibilityLabel("Remove frame")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    private var image: UIImage? {
        guard let data = Data(base64Encoded: frame.jpeg) else { return nil }
        return UIImage(data: data)
    }
}
