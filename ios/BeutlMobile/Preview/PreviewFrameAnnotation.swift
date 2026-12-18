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
                    // Dims outside the mark only, so the marked area stays as bright as the frame.
                    Path { path in
                        path.addRect(CGRect(origin: .zero, size: size))
                        path.addRect(mark)
                    }
                    .fill(Color.black.opacity(0.5), style: FillStyle(eoFill: true))
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(BeutlTheme.accent.opacity(0.12))
                        .strokeBorder(BeutlTheme.accentBright, lineWidth: 2)
                        .frame(width: mark.width, height: mark.height)
                        .position(x: mark.midX, y: mark.midY)
                        .shadow(color: .black.opacity(0.45), radius: 3)
                    ForEach(corners(mark), id: \.self) { point in
                        Circle()
                            .fill(.white)
                            .frame(width: 12, height: 12)
                            .overlay(Circle().strokeBorder(BeutlTheme.accent, lineWidth: 2.5))
                            .shadow(color: .black.opacity(0.35), radius: 2)
                            .position(point)
                    }
                }
            }
            // The whole frame takes the drag, also before anything is marked, when the stack has nothing in it.
            .frame(width: size.width, height: size.height)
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

/// The preview pane while annotating: the frozen frame to drag an area on, and Cancel, Clear and Attach.
struct PreviewFrameAnnotationEditor: View {
    @Bindable var annotation: PreviewFrameAnnotation
    let onDone: (RemoteFrameAttachment?) -> Void

    var body: some View {
        VStack(spacing: 14) {
            HStack(spacing: 10) {
                Button("Cancel") { annotation.cancel() }
                    .buttonStyle(.beutl(.secondary, size: .compact))
                    .accessibilityLabel("Cancel annotation")
                Spacer(minLength: 0)
                Label {
                    Text(verbatim: timecode)
                        .monospacedDigit()
                } icon: {
                    Image(systemName: "viewfinder")
                }
                .font(.footnote.weight(.semibold))
                .foregroundStyle(BeutlTheme.textPrimary)
                .padding(.horizontal, 12)
                .frame(height: 34)
                .glassEffect(.regular, in: .capsule)
                Spacer(minLength: 0)
                Button {
                    onDone(annotation.makeAttachment())
                } label: {
                    Label("Attach", systemImage: "paperclip")
                }
                .buttonStyle(.beutl(.primary, size: .compact))
                .accessibilityLabel("Attach frame")
            }
            if let error = annotation.error {
                StatusCapsule(text: error, symbol: "exclamationmark.circle.fill", tint: BeutlTheme.danger)
            }
            if let image = annotation.image {
                Image(uiImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .overlay { FrameRegionEditor(annotation: annotation) }
                    .clipShape(.rect(cornerRadius: BeutlTheme.Radius.large, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: BeutlTheme.Radius.large, style: .continuous)
                            .strokeBorder(BeutlTheme.accent.opacity(0.6), lineWidth: 1.5)
                    }
            }
            HStack(spacing: 10) {
                Image(systemName: annotation.region == nil ? "hand.draw" : "checkmark.circle.fill")
                    .foregroundStyle(annotation.region == nil ? BeutlTheme.textSecondary : BeutlTheme.online)
                Text(annotation.region == nil
                     ? "Drag on the frame to mark the area to change, or attach the whole frame."
                     : "Area marked. Drag again to redraw it.")
                    .foregroundStyle(BeutlTheme.textSecondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if annotation.region != nil {
                    Button("Clear") { annotation.clearRegion() }
                        .buttonStyle(.beutl(.secondary, size: .compact))
                        .accessibilityLabel("Clear marked area")
                }
            }
            .font(.footnote)
        }
        .frame(maxWidth: .infinity)
    }

    private var timecode: String {
        String(localized: "Frame at \(PreviewTimecode.clock(annotation.time, showsHours: annotation.time >= 3600))")
    }
}

/// The attachment chip over a composer: the captured frame with its marked area, its time and the area's size.
struct FrameAttachmentChip: View {
    let frame: RemoteFrameAttachment
    var dismiss: (() -> Void)?

    var body: some View {
        HStack(spacing: 10) {
            Group {
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                } else {
                    Image(systemName: "photo")
                        .foregroundStyle(BeutlTheme.textSecondary)
                }
            }
            .frame(width: 64, height: 36)
            .background(BeutlTheme.surfaceRaised)
            .clipShape(.rect(cornerRadius: 8, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(frame.rectangle == nil ? BeutlTheme.border : BeutlTheme.accent, lineWidth: 1.5)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: String(localized: "Frame at \(PreviewTimecode.clock(frame.time, showsHours: frame.time >= 3600))"))
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(BeutlTheme.textPrimary)
                Text(frame.rectangle == nil
                     ? String(localized: "Whole frame")
                     : String(localized: "Marked area \(Int(frame.rectangle?.width.rounded() ?? 0)) × \(Int(frame.rectangle?.height.rounded() ?? 0))"))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(BeutlTheme.textSecondary)
            }
            if let dismiss {
                Button(action: dismiss) {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(BeutlTheme.textSecondary)
                        .frame(width: 26, height: 26)
                        .background(BeutlTheme.surfaceHigh, in: .circle)
                        .contentShape(.circle)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Remove frame")
            }
        }
        .padding(.leading, 8)
        .padding(.trailing, dismiss == nil ? 12 : 8)
        .frame(height: 52)
        .glassEffect(.regular, in: .rect(cornerRadius: 16, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    private var image: UIImage? {
        guard let data = Data(base64Encoded: frame.jpeg) else { return nil }
        return UIImage(data: data)
    }
}
