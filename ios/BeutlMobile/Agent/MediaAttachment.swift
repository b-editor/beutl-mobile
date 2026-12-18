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
        HStack(spacing: 8) {
            Image(systemName: material.isImage ? "photo" : "film")
                .foregroundStyle(BeutlTheme.accent)
            Text(material.name)
                .font(.footnote.weight(.medium))
                .lineLimit(1)
                .truncationMode(.middle)
            if isUploading {
                ProgressView().controlSize(.mini)
            }
            Button(action: onRemove) {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .bold))
                    .frame(width: 22, height: 22)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Remove attachment")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .glassEffect(.regular, in: .capsule)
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
