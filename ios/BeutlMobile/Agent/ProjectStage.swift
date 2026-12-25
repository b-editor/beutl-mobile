import SwiftUI
import UIKit

/// How much room the stage takes over the conversation.
enum StageSize: Equatable, Sendable {
    /// The picture across the screen's width, in the scene's aspect ratio.
    case regular
    /// Folded into a bar with a small picture, while typing or reading back.
    case mini
}

/// The stage's geometry, worked out from the screen's size and the scene's aspect ratio. Pure, so it is tested.
enum ProjectStageLayout {
    /// The space on either side of the stage.
    static let margin: CGFloat = 12
    /// The folded bar's height.
    static let miniHeight: CGFloat = 64
    /// The picture's height in the folded bar; its width follows the scene, up to 16:9.
    static let miniPictureHeight: CGFloat = 48
    /// The most of the screen's height the open stage takes, so the conversation keeps most of it.
    static let maxShare: CGFloat = 0.34
    /// The open stage is never shorter than this, so a very wide scene still reads.
    static let minRegularHeight: CGFloat = 150
    /// A drag on the stage further than this, or flung faster than ``flickVelocity``, folds or opens it.
    static let dragThreshold: CGFloat = 36
    static let flickVelocity: CGFloat = 500

    /// The open stage's height: the scene at the stage's full width, held between the minimum and the share of the
    /// screen's height.
    static func regularHeight(width: CGFloat, screenHeight: CGFloat, aspectRatio: Double) -> CGFloat {
        guard width > 0 else { return minRegularHeight }
        let ratio = aspectRatio > 0 ? aspectRatio : 16.0 / 9.0
        let natural = width / CGFloat(ratio)
        let limit = max(minRegularHeight, screenHeight * maxShare)
        return min(max(natural, minRegularHeight), limit)
    }

    /// The stage's height in `size`.
    static func height(_ size: StageSize, width: CGFloat, screenHeight: CGFloat, aspectRatio: Double) -> CGFloat {
        switch size {
        case .regular: regularHeight(width: width, screenHeight: screenHeight, aspectRatio: aspectRatio)
        case .mini: miniHeight
        }
    }

    /// The picture's frame inside the stage: all of it when open, a box at the leading edge when folded.
    static func pictureFrame(_ size: StageSize, stageWidth: CGFloat, stageHeight: CGFloat, aspectRatio: Double)
        -> CGRect
    {
        switch size {
        case .regular:
            return CGRect(x: 0, y: 0, width: stageWidth, height: stageHeight)
        case .mini:
            let ratio = min(max(aspectRatio > 0 ? aspectRatio : 16.0 / 9.0, 1), 16.0 / 9.0)
            let height = miniPictureHeight
            let inset = (miniHeight - height) / 2
            return CGRect(x: inset, y: inset, width: (height * CGFloat(ratio)).rounded(), height: height)
        }
    }

    /// Where a drag on the stage leaves it: folded when pushed up, open when pulled down, unchanged when short.
    ///
    /// - Parameters:
    ///   - translation: The drag's vertical translation; negative is upwards.
    ///   - velocity: The finger's vertical velocity in points per second; negative is upwards.
    static func size(after translation: CGFloat, velocity: CGFloat, from size: StageSize) -> StageSize {
        if translation < -dragThreshold || velocity < -flickVelocity { return .mini }
        if translation > dragThreshold || velocity > flickVelocity { return .regular }
        return size
    }

    /// Where a drag on the stage leaves it, from its whole translation and velocity: a drag that went more sideways
    /// than up or down leaves the size as it is, as it never moved the stage.
    static func size(after translation: CGSize, velocity: CGSize, from size: StageSize) -> StageSize {
        guard abs(translation.height) > abs(translation.width) else { return size }
        return self.size(after: translation.height, velocity: velocity.height, from: size)
    }
}

/// The project's live picture over its conversation: open across the screen, or folded into a bar. A tap opens the
/// full preview; dragging it up folds it and down opens it.
///
/// The picture is the desktop's stream once its first frame arrives; until then, and while the desktop is offline,
/// the latest frame or the project's thumbnail stands in. One picture view moves between the two sizes, so the
/// stream is not restarted by folding.
struct ProjectStage: View {
    let preview: PreviewModel
    let backdrop: any AgentBackdropSource
    let size: StageSize
    /// The scene's aspect ratio: the playback's once it arrives, the project's scene before.
    var aspectRatio: Double
    var isOffline = false
    /// Opens the full preview.
    var onExpand: () -> Void
    var onResize: (StageSize) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var width: CGFloat = 0
    @State private var dragOffset: CGFloat = 0

    /// The open height, given by the screen.
    let regularHeight: CGFloat

    /// The height at rest, and while dragged: the stage gives a quarter of the drag, so it follows the finger
    /// without leaving its size before the drag commits.
    private var height: CGFloat {
        let rest = size == .mini ? ProjectStageLayout.miniHeight : regularHeight
        return max(ProjectStageLayout.miniHeight, rest + dragOffset * 0.25)
    }

    var body: some View {
        let picture = ProjectStageLayout.pictureFrame(
            size, stageWidth: width, stageHeight: height, aspectRatio: aspectRatio)
        let radius = size == .mini ? BeutlTheme.Radius.large - 2 : BeutlTheme.Radius.large + 2
        ZStack(alignment: .topLeading) {
            BeutlTheme.surface
            StagePicture(
                preview: preview, still: preview.liveFrame ?? backdrop.image, aspectRatio: aspectRatio,
                fillsLetterbox: size == .regular)
                .frame(width: max(0, picture.width), height: max(0, picture.height))
                .clipShape(.rect(cornerRadius: size == .mini ? 10 : 0, style: .continuous))
                .offset(x: picture.minX, y: picture.minY)
            // Only the shown size's controls exist, so the hidden ones are neither tapped nor read out.
            if size == .regular {
                regularOverlay
                    .frame(width: width, height: height)
                    .transition(.opacity)
            } else {
                miniBar(pictureWidth: picture.maxX)
                    .frame(width: width, height: height)
                    .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: height)
        .onGeometryChange(for: CGFloat.self, of: \.size.width) { width = $0 }
        .clipShape(.rect(cornerRadius: radius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .strokeBorder(BeutlTheme.borderStrong)
        }
        .contentShape(.rect(cornerRadius: radius, style: .continuous))
        .onTapGesture(perform: onExpand)
        .gesture(
            DragGesture(minimumDistance: 12)
                .onChanged { value in
                    guard abs(value.translation.height) > abs(value.translation.width) else { return }
                    dragOffset = value.translation.height
                }
                .onEnded { value in
                    let next = ProjectStageLayout.size(
                        after: value.translation, velocity: value.velocity, from: size)
                    withAnimation(reduceMotion ? .easeOut(duration: 0.2) : BeutlTheme.morph) {
                        dragOffset = 0
                        if next != size { onResize(next) }
                    }
                })
        .animation(reduceMotion ? .easeOut(duration: 0.2) : BeutlTheme.morph, value: size)
        .accessibilityElement(children: .contain)
        .accessibilityAction(named: size == .mini ? Text("Open the Stage") : Text("Fold the Stage")) {
            onResize(size == .mini ? .regular : .mini)
        }
    }

    // MARK: Open

    private var regularOverlay: some View {
        ZStack(alignment: .bottom) {
            LinearGradient(
                stops: [.init(color: .black.opacity(0), location: 0.55), .init(color: .black.opacity(0.6), location: 1)],
                startPoint: .top, endPoint: .bottom)
                .allowsHitTesting(false)
            VStack(spacing: 0) {
                HStack {
                    StageStatusChip(preview: preview, isOffline: isOffline)
                    Spacer()
                }
                Spacer(minLength: 0)
                HStack(alignment: .bottom, spacing: 8) {
                    StagePlayButton(preview: preview, isOffline: isOffline)
                    StageTimecode(preview: preview)
                    Spacer(minLength: 0)
                    PreviewMuteButton(model: preview, size: 36)
                        .symbolVariant(.fill)
                        .font(.system(size: 14, weight: .semibold))
                        .buttonStyle(.plain)
                        .foregroundStyle(.white)
                        .glassEffect(.regular.interactive(), in: .circle)
                    Button(action: onExpand) {
                        Image(systemName: "arrow.up.left.and.arrow.down.right")
                            .font(.system(size: 14, weight: .semibold))
                            .frame(width: 36, height: 36)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.white)
                    .glassEffect(.regular.interactive(), in: .circle)
                    .accessibilityLabel("Open Preview")
                }
                .padding(10)
            }
            StageProgressLine(preview: preview)
        }
    }

    // MARK: Folded

    private func miniBar(pictureWidth: CGFloat) -> some View {
        HStack(spacing: 10) {
            Color.clear.frame(width: pictureWidth)
            VStack(alignment: .leading, spacing: 2) {
                Text(sceneName)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(BeutlTheme.textPrimary)
                    .lineLimit(1)
                Group {
                    if isOffline {
                        Text("Desktop is offline")
                    } else if let failure = StageStatusChip.failure(of: preview) {
                        Button {
                            preview.tryAgain()
                        } label: {
                            Label("Try Again", systemImage: "arrow.clockwise")
                                .foregroundStyle(BeutlTheme.attention)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(Text("\(failure). Try Again"))
                    } else if preview.stream == .live {
                        StageTimecode(preview: preview, plain: true)
                    } else {
                        Text("Connecting…")
                    }
                }
                .font(.caption)
                .foregroundStyle(BeutlTheme.textSecondary)
            }
            Spacer(minLength: 0)
            StagePlayButton(preview: preview, isOffline: isOffline, plain: true)
            Button {
                onResize(.regular)
            } label: {
                Image(systemName: "chevron.down")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(BeutlTheme.textSecondary)
                    .frame(width: 40, height: 44)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Open the Stage")
        }
        .padding(.trailing, 6)
    }

    private var sceneName: String {
        preview.playback.map { PreviewSceneName.of($0.scene) } ?? String(localized: "Preview")
    }
}

/// The picture on the stage: the stream over the latest still, in the scene's aspect ratio, with the still blurred
/// into the bars a different shape leaves.
struct StagePicture: View {
    let preview: PreviewModel
    /// The stream's latest frame or the project's thumbnail.
    let still: UIImage?
    /// The scene's aspect ratio; the playback's when nil.
    var aspectRatio: Double?
    var fillsLetterbox = true

    /// The video has drawn since the stream went live, so a sample cleared by a scene switch does not hide it.
    @State private var hasDrawn = false

    /// Whether the stream is drawing: connected, with a first frame of video. A generated picture draws itself, so it
    /// is ready as soon as the stream is.
    private var isLive: Bool {
        guard preview.stream == .live else { return false }
        switch preview.picture {
        case .none: return false
        case .pattern: return true
        case .video: return preview.liveFrame != nil || hasDrawn
        }
    }

    var body: some View {
        ZStack {
            Color.black
            if let still, fillsLetterbox {
                // Laid out at the stage's size, never larger, however the still is shaped.
                Color.clear
                    .overlay {
                        Image(uiImage: still)
                            .resizable()
                            .aspectRatio(contentMode: .fill)
                            .blur(radius: 28)
                            .opacity(0.5)
                    }
                    .clipped()
            }
            // The scene's rectangle, fitted in the stage; the still fills it and the stream draws over it.
            Color.clear
                .aspectRatio(aspectRatio ?? preview.aspectRatio, contentMode: .fit)
                .overlay {
                    ZStack {
                        if let still {
                            Image(uiImage: still)
                                .resizable()
                                .aspectRatio(contentMode: .fill)
                        }
                        if preview.picture.isSome {
                            PreviewPictureView(model: preview)
                                .opacity(isLive ? 1 : 0)
                        }
                    }
                }
                .clipped()
        }
        .clipped()
        .animation(.easeOut(duration: 0.35), value: isLive)
        .onChange(of: preview.liveFrame != nil, initial: true) { _, hasFrame in
            if hasFrame, preview.stream == .live { hasDrawn = true }
        }
        .onChange(of: preview.stream) { _, stream in
            if stream != .live { hasDrawn = false }
        }
        .accessibilityHidden(true)
    }
}

/// Play and pause on the stage.
private struct StagePlayButton: View {
    let preview: PreviewModel
    var isOffline = false
    /// In the folded bar: a bare glyph on the bar's surface, not glass over the picture.
    var plain = false

    var body: some View {
        Button {
            Task { await preview.togglePlay() }
        } label: {
            Image(systemName: preview.isPlaying ? "pause.fill" : "play.fill")
                .font(.system(size: plain ? 17 : 14, weight: .semibold))
                .contentTransition(.symbolEffect(.replace))
                .frame(width: plain ? 40 : 36, height: plain ? 44 : 36)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .foregroundStyle(plain ? BeutlTheme.textPrimary : .white)
        .modifier(GlassCircle(isOn: !plain))
        .disabled(preview.playback == nil || isOffline)
        .opacity(preview.playback == nil || isOffline ? 0.4 : 1)
        .accessibilityLabel(preview.isPlaying ? "Pause" : "Play")
    }
}

private struct GlassCircle: ViewModifier {
    let isOn: Bool

    func body(content: Content) -> some View {
        if isOn {
            content.glassEffect(.regular.interactive(), in: .circle)
        } else {
            content
        }
    }
}

/// "00:12 / 00:44", following the playhead while playing.
private struct StageTimecode: View {
    let preview: PreviewModel
    /// Bare text, as in the folded bar.
    var plain = false

    var body: some View {
        if preview.playback != nil {
            TimelineView(.animation(minimumInterval: 1.0 / 10, paused: !preview.isPlaying)) { context in
                let _ = context.date
                let showsHours = PreviewTimecode.showsHours(duration: preview.duration)
                let now = PreviewTimecode.clock(preview.currentPosition, showsHours: showsHours)
                let total = PreviewTimecode.clock(preview.duration, showsHours: showsHours)
                Text(verbatim: "\(now) / \(total)")
                    .monospacedDigit()
            }
            .font(plain ? .caption : .caption.weight(.semibold))
            .foregroundStyle(plain ? BeutlTheme.textSecondary : .white)
            .padding(.horizontal, plain ? 0 : 11)
            .frame(height: plain ? nil : 36)
            .modifier(GlassCapsule(isOn: !plain))
            .accessibilityHidden(true)
        }
    }
}

private struct GlassCapsule: ViewModifier {
    let isOn: Bool

    func body(content: Content) -> some View {
        if isOn {
            content.glassEffect(.regular, in: .capsule)
        } else {
            content
        }
    }
}

/// The playhead's share of the scene, as a thin line along the stage's bottom edge.
private struct StageProgressLine: View {
    let preview: PreviewModel

    var body: some View {
        if preview.playback != nil, preview.duration > 0 {
            TimelineView(.animation(minimumInterval: 1.0 / 15, paused: !preview.isPlaying)) { context in
                let _ = context.date
                GeometryReader { geometry in
                    let share = min(1, max(0, preview.currentPosition / max(preview.lastFrameTime, 0.001)))
                    Rectangle()
                        .fill(.white.opacity(0.85))
                        .frame(width: geometry.size.width * share, height: 2)
                        .frame(maxHeight: .infinity, alignment: .bottom)
                }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
}

/// Why there is no live picture: connecting, failed with a retry, or the desktop offline. Nothing while live.
private struct StageStatusChip: View {
    let preview: PreviewModel
    var isOffline = false

    var body: some View {
        Group {
            if isOffline {
                chip(symbol: "moon.zzz.fill", text: String(localized: "Desktop is offline"))
            } else if let message = Self.failure(of: preview) {
                failure(message)
            } else if preview.loadState == .loading || preview.stream == .connecting || preview.stream == .idle {
                HStack(spacing: 7) {
                    ProgressView()
                        .controlSize(.mini)
                        .tint(.white)
                    Text("Connecting…")
                }
                .modifier(ChipStyle())
            }
        }
        .padding(10)
        .animation(.easeOut(duration: 0.2), value: preview.stream)
    }

    /// Why the playback or the stream failed, or nil while neither has.
    static func failure(of preview: PreviewModel) -> String? {
        if case .failed(let message) = preview.loadState { return message }
        if case .failed(let message) = preview.stream { return message }
        return nil
    }

    private func chip(symbol: String, text: String) -> some View {
        Label(text, systemImage: symbol)
            .modifier(ChipStyle())
    }

    private func failure(_ message: String) -> some View {
        Button {
            preview.tryAgain()
        } label: {
            Label {
                Text("Try Again")
            } icon: {
                Image(systemName: "arrow.clockwise")
            }
            .modifier(ChipStyle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text("\(message). Try Again"))
    }

    private struct ChipStyle: ViewModifier {
        func body(content: Content) -> some View {
            content
                .font(.caption.weight(.semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 11)
                .frame(height: 30)
                .glassEffect(.regular, in: .capsule)
        }
    }
}
