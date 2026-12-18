import SwiftUI

// The project list's cards. A project whose agent works or waits for the user is a large tile led by its picture and
// its state; the others are a grid of thumbnails, as a media library shows them. See `docs/design-spec.md` §5.2.

/// A project whose agent is working or waiting for approval: its picture across the card, its state over it.
struct ActiveProjectTile: View {
    let row: ProjectRow
    let thumbnails: ThumbnailCache
    var isSelected = false

    private var waits: Bool { row.badge == .needsApproval }

    var body: some View {
        ProjectThumbnailView(row: row, thumbnails: thumbnails, cornerRadius: 0, placeholderSize: 30)
            .aspectRatio(16 / 9, contentMode: .fit)
            .overlay {
                LinearGradient(
                    stops: [
                        .init(color: .black.opacity(0.35), location: 0),
                        .init(color: .black.opacity(0), location: 0.3),
                        .init(color: .black.opacity(0.1), location: 0.5),
                        .init(color: .black.opacity(0.82), location: 1),
                    ],
                    startPoint: .top, endPoint: .bottom)
            }
            .overlay(alignment: .topLeading) {
                AgentStatePill(state: row.badge)
                    .padding(12)
            }
            .overlay(alignment: .topTrailing) {
                if row.threadCount > 0 {
                    ThreadCountChip(total: row.threadCount, unread: row.unreadThreadCount)
                        .padding(12)
                }
            }
            .overlay(alignment: .bottomLeading) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(row.name)
                        .font(.title3.weight(.bold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    Text(statusLine)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.white.opacity(0.78))
                        .lineLimit(1)
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 14)
            }
            .overlay(alignment: .bottom) {
                if row.badge == .working {
                    WorkingBar()
                }
            }
            .clipShape(.rect(cornerRadius: BeutlTheme.Radius.large + 2, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: BeutlTheme.Radius.large + 2, style: .continuous)
                    .strokeBorder(
                        isSelected ? BeutlTheme.accent : waits ? BeutlTheme.attention.opacity(0.75) : BeutlTheme.border,
                        lineWidth: isSelected || waits ? 2 : 1)
            }
            .shadow(color: waits ? BeutlTheme.attention.opacity(0.22) : .clear, radius: 18, y: 6)
            .contentShape(.rect(cornerRadius: BeutlTheme.Radius.large + 2, style: .continuous))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(row.name)
            .accessibilityValue(accessibilityValue)
            .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }

    private var statusLine: String {
        let state = waits
            ? String(localized: "Waiting for your approval")
            : String(localized: "The agent is working")
        guard let edited = row.lastEdited else { return state }
        let time = edited.formatted(.relative(presentation: .named, unitsStyle: .abbreviated))
        return "\(state) · \(time)"
    }

    private var accessibilityValue: String {
        var parts = [statusLine]
        if row.threadCount > 0 { parts.append(ThreadCountChip.description(total: row.threadCount, unread: row.unreadThreadCount)) }
        if row.isOpenOnDesktop { parts.append(String(localized: "Open on the desktop")) }
        return parts.joined(separator: ", ")
    }
}

/// A project in the grid: its thumbnail with its length, then its name and when it was last edited.
struct ProjectGridCard: View {
    let row: ProjectRow
    let thumbnails: ThumbnailCache
    var isSelected = false

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            ProjectThumbnailView(row: row, thumbnails: thumbnails)
                .aspectRatio(16 / 9, contentMode: .fit)
                .overlay(alignment: .bottomTrailing) {
                    if let length = row.length, !row.isMissing {
                        PictureChip(text: length)
                            .padding(6)
                    }
                }
                .overlay(alignment: .bottomLeading) {
                    if row.isOpenOnDesktop {
                        PictureChip(symbol: "macwindow")
                            .padding(6)
                            .accessibilityLabel("Open on the desktop")
                    }
                }
                .overlay {
                    if isSelected {
                        RoundedRectangle(cornerRadius: BeutlTheme.Radius.medium, style: .continuous)
                            .strokeBorder(BeutlTheme.accent, lineWidth: 2.5)
                    }
                }

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    if row.unreadThreadCount > 0 {
                        Circle()
                            .fill(BeutlTheme.accentBright)
                            .frame(width: 7, height: 7)
                            .accessibilityLabel("Unread")
                    }
                    Text(row.name)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(row.isMissing ? BeutlTheme.textSecondary : BeutlTheme.textPrimary)
                        .lineLimit(1)
                }
                if row.isMissing {
                    Label("Missing on the desktop", systemImage: "exclamationmark.triangle.fill")
                        .labelStyle(.titleAndIcon)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(BeutlTheme.danger)
                        .lineLimit(1)
                } else {
                    Text(meta)
                        .font(.caption)
                        .foregroundStyle(BeutlTheme.textTertiary)
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, 2)
        }
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    /// "20 min. ago · 3 threads".
    private var meta: String {
        var parts: [String] = []
        if let edited = row.lastEdited {
            parts.append(edited.formatted(.relative(presentation: .named, unitsStyle: .abbreviated)))
        }
        if row.threadCount > 0 {
            parts.append(row.threadCount == 1
                ? String(localized: "1 thread")
                : String(localized: "\(row.threadCount) threads"))
        }
        if parts.isEmpty, let resolution = row.resolution { parts.append(resolution) }
        return parts.joined(separator: " · ")
    }
}

/// A repository hosted on the account and not cloned on the desktop yet. Opening it clones it there.
struct HostedRepositoryCard: View {
    let repository: RemoteHostedRepository
    let isOpening: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            ZStack {
                LinearGradient(
                    colors: [Color(hex: 0x1B2A4A), Color(hex: 0x14161B)], startPoint: .topLeading,
                    endPoint: .bottomTrailing)
                if isOpening {
                    ProgressView()
                        .tint(.white)
                } else {
                    Image(systemName: "icloud.and.arrow.down")
                        .font(.system(size: 26, weight: .medium))
                        .symbolRenderingMode(.hierarchical)
                        .foregroundStyle(BeutlTheme.accentBright)
                }
            }
            .aspectRatio(16 / 9, contentMode: .fit)
            .clipShape(.rect(cornerRadius: BeutlTheme.Radius.medium, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: BeutlTheme.Radius.medium, style: .continuous)
                    .strokeBorder(BeutlTheme.border)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(repository.name)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(BeutlTheme.textPrimary)
                    .lineLimit(1)
                Text(isOpening ? String(localized: "Cloning on the desktop…") : String(localized: "Tap to clone and open"))
                    .font(.caption)
                    .foregroundStyle(isOpening ? BeutlTheme.textSecondary : BeutlTheme.accentBright)
                    .lineLimit(1)
            }
            .padding(.horizontal, 2)
        }
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
        .accessibilityHint("Clones the repository on the desktop and opens it")
    }
}

/// A small label over a thumbnail: a length, or a symbol such as "open on the desktop".
struct PictureChip: View {
    var text: String?
    var symbol: String?

    init(text: String) { self.text = text }
    init(symbol: String) { self.symbol = symbol }

    var body: some View {
        Group {
            if let text {
                Text(text)
                    .font(.caption2.weight(.semibold))
                    .monospacedDigit()
            } else if let symbol {
                Image(systemName: symbol)
                    .font(.system(size: 10, weight: .bold))
            }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
        .background(.black.opacity(0.62), in: .rect(cornerRadius: 6, style: .continuous))
    }
}

/// The project's threads over its picture, with how many are unread.
struct ThreadCountChip: View {
    let total: Int
    let unread: Int

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: "bubble.left.and.bubble.right.fill")
                .font(.system(size: 10, weight: .semibold))
            Text(total, format: .number)
                .monospacedDigit()
            if unread > 0 {
                Text(unread, format: .number)
                    .monospacedDigit()
                    .font(.caption2.weight(.heavy))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 5)
                    .frame(minWidth: 17, minHeight: 17)
                    .background(BeutlTheme.accent, in: .capsule)
            }
        }
        .font(.caption.weight(.semibold))
        .foregroundStyle(.white)
        .padding(.leading, 9)
        .padding(.trailing, unread > 0 ? 4 : 9)
        .padding(.vertical, 4)
        .background(.black.opacity(0.55), in: .capsule)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Self.description(total: total, unread: unread))
    }

    static func description(total: Int, unread: Int) -> String {
        unread > 0 ? String(localized: "\(total) threads, \(unread) unread") : String(localized: "\(total) threads")
    }
}

/// The thumbnail, fetched at the size it is shown.
struct ProjectThumbnailView: View {
    let row: ProjectRow
    let thumbnails: ThumbnailCache
    var cornerRadius: CGFloat = BeutlTheme.Radius.medium
    var placeholderSize: CGFloat = 22
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        GeometryReader { geometry in
            let maxSize = Int((max(geometry.size.width, geometry.size.height) * displayScale).rounded(.up))
            ZStack {
                LinearGradient(
                    colors: [BeutlTheme.surfaceRaised, BeutlTheme.surface], startPoint: .top, endPoint: .bottom)
                if let image = thumbnails.image(for: row.id) {
                    Image(uiImage: image)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: geometry.size.width, height: geometry.size.height)
                        .clipped()
                        .transition(.opacity)
                } else {
                    Image(systemName: row.isMissing ? "questionmark.folder" : "film")
                        .font(.system(size: placeholderSize, weight: .regular))
                        .foregroundStyle(BeutlTheme.textTertiary)
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
            .clipShape(.rect(cornerRadius: cornerRadius, style: .continuous))
            .overlay {
                if cornerRadius > 0 {
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .strokeBorder(BeutlTheme.border)
                }
            }
            .saturation(row.isMissing ? 0 : 1)
            .opacity(row.isMissing ? 0.45 : 1)
            .animation(.easeOut(duration: 0.2), value: thumbnails.entries[row.id]?.version)
            .task(id: "\(row.thumbnailVersion ?? "")@\(maxSize)") {
                await thumbnails.load(id: row.id, version: row.thumbnailVersion, maxSize: maxSize)
            }
        }
        .accessibilityHidden(true)
    }
}
