import Foundation
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// A photo or video imported into the project's materials, shown above the composer until sent or removed.
struct MaterialAttachmentChip: View {
    let material: RemoteMaterial
    let isUploading: Bool
    let onRemove: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(BeutlTheme.accent.opacity(0.16))
                if isUploading {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: material.isImage ? "photo.fill" : "film.fill")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(BeutlTheme.accentBright)
                }
            }
            .frame(width: 36, height: 36)
            VStack(alignment: .leading, spacing: 1) {
                Text(material.name)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(BeutlTheme.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(isUploading
                     ? String(localized: "Adding to the project…")
                     : material.isImage ? String(localized: "Photo in the project") : String(localized: "Video in the project"))
                    .font(.caption)
                    .foregroundStyle(BeutlTheme.textSecondary)
            }
            .frame(maxWidth: 180, alignment: .leading)
            Button(action: onRemove) {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(BeutlTheme.textSecondary)
                    .frame(width: 26, height: 26)
                    .background(BeutlTheme.surfaceHigh, in: .circle)
                    .contentShape(.circle)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Remove attachment")
        }
        .padding(.leading, 8)
        .padding(.trailing, 8)
        .frame(height: 52)
        .glassEffect(.regular, in: .rect(cornerRadius: 16, style: .continuous))
        .accessibilityElement(children: .combine)
    }
}

/// A picked movie copied to a temporary file by PhotosPicker without loading the whole video into memory.
private struct PickedMovieFile: Transferable {
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .movie) { received in
            let extensionName = received.file.pathExtension.isEmpty ? "mov" : received.file.pathExtension
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent("beutl-picked-\(UUID().uuidString).\(extensionName)")
            try FileManager.default.copyItem(at: received.file, to: url)
            return PickedMovieFile(url: url)
        }
    }
}

/// Reads a picked photo or video into a temporary file that can be uploaded to the desktop. Videos are copied as
/// files; only still images are loaded as Data.
@MainActor
func loadPickedMediaFile(_ item: PhotosPickerItem) async -> URL? {
    let types = item.supportedContentTypes
    if types.contains(where: { $0.conforms(to: .movie) })
        || (types.isEmpty && item.supportedContentTypes.isEmpty)
    {
        return (try? await item.loadTransferable(type: PickedMovieFile.self))?.url
    }
    let type = types.first { $0.conforms(to: .image) } ?? types.first
    guard let data = try? await item.loadTransferable(type: Data.self) else { return nil }
    let extensionName = type?.preferredFilenameExtension ?? "dat"
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("beutl-picked-\(UUID().uuidString).\(extensionName)")
    do {
        try data.write(to: url, options: .atomic)
        return url
    } catch {
        return nil
    }
}
