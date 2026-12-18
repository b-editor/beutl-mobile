import SwiftUI

/// A project on the list: thumbnail, name, scene details and agent activity.
struct ProjectRowView: View {
    let row: ProjectRow
    let thumbnails: ThumbnailCache

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            ProjectThumbnailView(row: row, thumbnails: thumbnails)
                .frame(width: Self.thumbnailWidth, height: Self.thumbnailWidth * 9 / 16)
                .overlay(alignment: .bottomLeading) {
                    if row.isOpenOnDesktop {
                        OpenOnDesktopMarker()
                            .padding(5)
                    }
                }

            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(row.name)
                        .font(.headline)
                        .foregroundStyle(row.isMissing ? BeutlTheme.textSecondary : BeutlTheme.textPrimary)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    if row.threadCount > 0 {
                        ThreadCount(total: row.threadCount, unread: row.unreadThreadCount)
                    }
                }

                if row.isMissing {
                    Label("Missing on the desktop", systemImage: "exclamationmark.triangle.fill")
                        .font(.subheadline)
                        .foregroundStyle(BeutlTheme.missing)
                        .labelStyle(.titleAndIcon)
                } else {
                    Text(details)
                        .font(.subheadline)
                        .monospacedDigit()
                        .foregroundStyle(BeutlTheme.textSecondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)

                    HStack(spacing: 8) {
                        AgentStateBadge(badge: row.badge)
                        Spacer(minLength: 0)
                        if let edited = row.lastEdited {
                            Text(edited, format: .relative(presentation: .named, unitsStyle: .abbreviated))
                                .font(.caption)
                                .foregroundStyle(BeutlTheme.textTertiary)
                                .lineLimit(1)
                        }
                    }
                    .padding(.top, 2)
                }
            }
        }
        .padding(12)
        .background(BeutlTheme.surface, in: .rect(cornerRadius: 16))
        .overlay {
            RoundedRectangle(cornerRadius: 16)
                .strokeBorder(row.badge == .needsApproval && !row.isMissing
                    ? BeutlTheme.attention.opacity(0.45) : BeutlTheme.stroke)
        }
        .contentShape(.rect(cornerRadius: 16))
        .accessibilityElement(children: .combine)
    }

    static let thumbnailWidth: CGFloat = 112

    private var details: String {
        [row.resolution, row.frameRate, row.length].compactMap(\.self).joined(separator: " · ")
    }
}

/// A hosted repository on the account that is not cloned on the desktop yet.
struct HostedRepositoryRowView: View {
    let repository: RemoteHostedRepository
    let isOpening: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 10)
                    .fill(BeutlTheme.surface)
                Image(systemName: "icloud")
                    .font(.title2)
                    .foregroundStyle(BeutlTheme.textTertiary)
            }
            .frame(width: ProjectRowView.thumbnailWidth, height: ProjectRowView.thumbnailWidth * 9 / 16)
            .overlay {
                RoundedRectangle(cornerRadius: 10).strokeBorder(BeutlTheme.strokeStrong)
            }

            VStack(alignment: .leading, spacing: 5) {
                Text(repository.name)
                    .font(.headline)
                    .foregroundStyle(BeutlTheme.textPrimary)
                    .lineLimit(1)
                Text("Hosted repository")
                    .font(.subheadline)
                    .foregroundStyle(BeutlTheme.textSecondary)
                HStack(spacing: 8) {
                    if isOpening {
                        ProgressView()
                            .controlSize(.small)
                        Text("Cloning on the desktop…")
                            .foregroundStyle(BeutlTheme.textSecondary)
                    } else {
                        Label("Tap to clone and open", systemImage: "arrow.down.circle")
                            .foregroundStyle(BeutlTheme.accent)
                    }
                    Spacer(minLength: 0)
                    if let updated = ProjectRow.parseDate(repository.updatedAt) {
                        Text(updated, format: .relative(presentation: .named, unitsStyle: .abbreviated))
                            .font(.caption)
                            .foregroundStyle(BeutlTheme.textTertiary)
                            .lineLimit(1)
                    }
                }
                .font(.caption.weight(.semibold))
                .padding(.top, 2)
            }
        }
        .padding(12)
        .background(BeutlTheme.surface, in: .rect(cornerRadius: 16))
        .overlay {
            RoundedRectangle(cornerRadius: 16).strokeBorder(BeutlTheme.stroke)
        }
        .contentShape(.rect(cornerRadius: 16))
        .accessibilityElement(children: .combine)
    }
}

/// The project's threads, with a dot counting the unread ones.
private struct ThreadCount: View {
    let total: Int
    let unread: Int

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "bubble.left.and.bubble.right")
            Text("\(total)")
        }
        .font(.caption)
        .foregroundStyle(BeutlTheme.textTertiary)
        .overlay(alignment: .topLeading) {
            if unread > 0 {
                Text("\(unread)")
                    .font(.caption2.weight(.bold))
                    .monospacedDigit()
                    .foregroundStyle(.white)
                    .padding(.horizontal, 4)
                    .frame(minWidth: 16, minHeight: 16)
                    .background(BeutlTheme.accent, in: .capsule)
                    .offset(x: -12, y: -8)
            }
        }
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(unread > 0 ? "\(total) threads, \(unread) unread" : "\(total) threads")
    }
}

/// Marks a project that is open in Beutl on the desktop now.
private struct OpenOnDesktopMarker: View {
    var body: some View {
        Image(systemName: "macwindow")
            .font(.caption2.weight(.semibold))
            .foregroundStyle(BeutlTheme.textPrimary)
            .padding(4)
            .background(.black.opacity(0.55), in: .rect(cornerRadius: 5))
            .accessibilityLabel("Open on the desktop")
    }
}

/// What the project's agents are doing.
struct AgentStateBadge: View {
    let badge: ProjectRow.Badge

    var body: some View {
        switch badge {
        case .working:
            label("Working", systemImage: "sparkles", color: BeutlTheme.accent)
                .symbolEffect(.pulse, options: .repeating)
        case .needsApproval:
            label("Needs approval", systemImage: "hand.raised.fill", color: BeutlTheme.attention)
        case .idle:
            label("Idle", systemImage: "moon.zzz", color: BeutlTheme.textTertiary)
        }
    }

    private func label(_ title: String, systemImage: String, color: Color) -> some View {
        Label(title, systemImage: systemImage)
            .labelStyle(.titleAndIcon)
            .font(.caption.weight(.semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(color.opacity(0.15), in: .capsule)
            .fixedSize()
    }
}

/// The thumbnail, fetched at the size it is shown.
struct ProjectThumbnailView: View {
    let row: ProjectRow
    let thumbnails: ThumbnailCache
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        GeometryReader { geometry in
            let maxSize = Int((max(geometry.size.width, geometry.size.height) * displayScale).rounded(.up))
            ZStack {
                BeutlTheme.background
                if let image = thumbnails.image(for: row.id) {
                    Image(uiImage: image)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .transition(.opacity)
                } else {
                    Image(systemName: row.isMissing ? "questionmark.folder" : "film")
                        .font(.title2)
                        .foregroundStyle(BeutlTheme.textTertiary)
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
            .clipShape(.rect(cornerRadius: 10))
            .overlay {
                RoundedRectangle(cornerRadius: 10).strokeBorder(BeutlTheme.strokeStrong)
            }
            .opacity(row.isMissing ? 0.5 : 1)
            .animation(.easeOut(duration: 0.2), value: thumbnails.entries[row.id]?.version)
            .task(id: "\(row.thumbnailVersion ?? "")@\(maxSize)") {
                await thumbnails.load(id: row.id, version: row.thumbnailVersion, maxSize: maxSize)
            }
        }
        .accessibilityHidden(true)
    }
}
