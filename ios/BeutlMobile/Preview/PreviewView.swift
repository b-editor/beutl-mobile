import SwiftUI

/// The project's preview: the picture the desktop streams, with the playback controls under it, then the timeline
/// overview filling the space down to `composer`, the agent's composer. The project screen runs the model; it stays
/// running on the agent screen too (for the shared backdrop) and stops when the project closes or the app goes to the
/// background.
///
/// With the keyboard up, the composer rises with it and the timeline gives up its room; the player keeps its size.
/// On a side-by-side layout the agent's own composer is beside it, so `showsComposer` is false there.
///
/// The project screen keeps it laid out, inactive, beside the agent, so the swipe between them can slide it in and
/// move the shared picture to the player's frame, which it reports through `onPlayerFrame`. Until
/// `liveOpacity` reaches 1 the player draws only its stream over that picture.
struct PreviewView<Composer: View>: View {
    let model: PreviewModel
    var isActive = true
    /// The desktop is offline: this shows a cached project, so the stream cannot run.
    var isOffline = false
    /// The preview frame annotation state, when the project screen offers it.
    var annotation: PreviewFrameAnnotation?
    var onAnnotate: (() -> Void)?
    var onAnnotationDone: ((RemoteFrameAttachment?) -> Void)?
    /// How much of the live video shows over the shared picture.
    var liveOpacity = 1.0
    /// Whether the bottom composer is shown; false beside the agent on iPad, which has its own composer.
    var showsComposer = true
    /// Receives the player's frame in global coordinates whenever it moves.
    var onPlayerFrame: ((CGRect) -> Void)?
    private let composer: Composer
    @State private var isFullScreen = false
    /// The height left for the timeline overview.
    @State private var timelineRoom: CGFloat = 0
    @State private var contentWidth: CGFloat = 0
    @Environment(\.horizontalSizeClass) private var sizeClass

    init(
        model: PreviewModel, isActive: Bool = true, liveOpacity: Double = 1, startsFullScreen: Bool = false,
        showsComposer: Bool = true, onPlayerFrame: ((CGRect) -> Void)? = nil, isOffline: Bool = false,
        annotation: PreviewFrameAnnotation? = nil, onAnnotate: (() -> Void)? = nil,
        onAnnotationDone: ((RemoteFrameAttachment?) -> Void)? = nil,
        @ViewBuilder composer: () -> Composer
    ) {
        self.model = model
        self.composer = composer()
        self.onPlayerFrame = onPlayerFrame
        self.isActive = isActive
        self.isOffline = isOffline
        self.annotation = annotation
        self.onAnnotate = onAnnotate
        self.onAnnotationDone = onAnnotationDone
        self.liveOpacity = liveOpacity
        self.showsComposer = showsComposer
        _isFullScreen = State(initialValue: startsFullScreen)
    }

    var body: some View {
        VStack(spacing: 10) {
            if let annotation, annotation.isEditing, !isOffline {
                PreviewFrameAnnotationEditor(annotation: annotation) { attachment in
                    onAnnotationDone?(attachment)
                    if attachment != nil { annotation.isEditing = false }
                }
            } else {
                PreviewStage(
                    model: model, pictureOpacity: liveOpacity, showsStatus: isActive, isOffline: isOffline)
                    .clipShape(
                        RoundedRectangle(cornerRadius: ProjectSwitchTransition.playerCornerRadius, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: ProjectSwitchTransition.playerCornerRadius, style: .continuous)
                            .strokeBorder(BeutlTheme.border)
                            .opacity(liveOpacity)
                    }
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { onPlayerFrame?($0) }
                    .layoutPriority(1)
                PreviewScrubber(model: model)
                PreviewTransport(
                    model: model, compact: contentWidth > 0 && contentWidth < 360,
                    onFullScreen: { isFullScreen = true }, showsResolution: true, onAnnotate: onAnnotate)
                PreviewActionError(model: model)
                // Room that can shrink to nothing, so the keyboard takes it from the timeline and not from the player. The
                // timeline fills it, and leaves it while it is too short for one row.
                Color.clear
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .onGeometryChange(for: CGFloat.self, of: \.size.height) { timelineRoom = $0 }
                    .overlay(alignment: .top) {
                        if timelineRoom >= PreviewTimelineOverview.minimumHeight {
                            PreviewTimelineOverview(model: model)
                                .frame(maxHeight: .infinity, alignment: .top)
                        }
                    }
                    .padding(.top, 4)
            }
        }
        .animation(.easeOut(duration: 0.22), value: model.actionError)
        .animation(.easeOut(duration: 0.22), value: model.timeline?.scene)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { contentWidth = $0 }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if showsComposer {
                composer
                    .padding(.top, 10)
                    .padding(.bottom, 6)
            }
        }
        .padding(.horizontal, sizeClass == .regular ? 20 : 12)
        .padding(.top, 6)
        .frame(maxWidth: 1000)
        .frame(maxWidth: .infinity)
        .fullScreenCover(isPresented: $isFullScreen) {
            PreviewFullScreenView(model: model, isOffline: isOffline)
        }
    }
}

/// The picture in its scene's aspect ratio, with what the stream is doing over it.
struct PreviewStage: View {
    let model: PreviewModel
    /// How much of the stream shows. Below 1, or with nothing streamed yet, what is behind the stage shows through:
    /// the project screen's shared picture.
    var pictureOpacity: Double?
    var showsStatus = true
    var isOffline = false

    var body: some View {
        ZStack {
            // Holds the stage's size while nothing is drawn on it.
            Color.clear
            if let pictureOpacity {
                if model.picture.isSome {
                    ZStack {
                        Color.black
                        PreviewPictureView(model: model)
                    }
                    .opacity(pictureOpacity)
                }
            } else {
                Color.black
                PreviewPictureView(model: model)
            }
            if showsStatus {
                PreviewStatusOverlay(model: model, isOffline: isOffline)
            }
        }
        .aspectRatio(model.aspectRatio, contentMode: .fit)
    }
}

/// What the peer draws.
struct PreviewPictureView: View {
    let model: PreviewModel

    var body: some View {
        switch model.picture {
        case .none:
            Color.black
        case .video(let track):
            PreviewVideoView(track: track)
        case .pattern(let hue, let title):
            PreviewPatternView(model: model, hue: hue, title: title)
        }
    }
}

/// Connecting, or why there is no picture.
private struct PreviewStatusOverlay: View {
    let model: PreviewModel
    var isOffline = false

    var body: some View {
        Group {
            if isOffline {
                VStack(spacing: 8) {
                    Image(systemName: "moon.zzz")
                        .font(.title2)
                        .foregroundStyle(.white.opacity(0.7))
                    Text("Desktop is offline. Preview is unavailable.")
                        .font(.footnote)
                        .multilineTextAlignment(.center)
                        .foregroundStyle(.white.opacity(0.85))
                }
            } else if case .failed(let message) = model.loadState {
                failure(message)
            } else if case .failed(let message) = model.stream {
                failure(message)
            } else if model.loadState == .loading || model.stream == .connecting {
                VStack(spacing: 8) {
                    ProgressView()
                        .tint(.white)
                    Text("Connecting to the desktop…")
                        .font(.footnote)
                        .foregroundStyle(.white.opacity(0.8))
                }
            }
        }
        .padding(16)
        .animation(.easeOut(duration: 0.2), value: model.stream)
    }

    private func failure(_ message: String) -> some View {
        VStack(spacing: 8) {
            Image(systemName: "play.slash")
                .font(.title2)
                .foregroundStyle(.white.opacity(0.7))
            Text(message)
                .font(.footnote)
                .multilineTextAlignment(.center)
                .foregroundStyle(.white.opacity(0.85))
            Button("Try Again") { model.tryAgain() }
            .buttonStyle(.glass)
            .controlSize(.small)
        }
        .frame(maxWidth: 320)
    }
}

/// Why the last playback action failed, until it is put away.
struct PreviewActionError: View {
    let model: PreviewModel

    var body: some View {
        if let error = model.actionError {
            StatusCapsule(text: error, symbol: "exclamationmark.circle", tint: BeutlTheme.missing,
                          dismiss: { model.dismissActionError() })
                .transition(.opacity)
        }
    }
}

/// The scrubber with the playhead's timecode and the scene's length under it.
struct PreviewScrubber: View {
    let model: PreviewModel
    var tint: Color = BeutlTheme.accent

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !model.isPlaying || model.scrubPosition != nil)) {
            context in
            let now = model.currentPosition
            let _ = context.date
            let last = max(model.lastFrameTime, 1.0 / model.frameRate.framesPerSecond)
            let showsHours = PreviewTimecode.showsHours(duration: model.duration)
            VStack(spacing: 0) {
                Slider(
                    value: Binding(get: { min(now, last) }, set: { model.scrub(to: $0) }),
                    in: 0...last,
                    onEditingChanged: { editing in
                        if !editing { Task { await model.endScrub() } }
                    }
                )
                .tint(tint)
                .disabled(model.playback == nil)
                .accessibilityLabel("Playhead")
                .accessibilityValue(PreviewTimecode.format(now, rate: model.frameRate, showsHours: showsHours))
                HStack {
                    Text(PreviewTimecode.format(now, rate: model.frameRate, showsHours: showsHours))
                        .foregroundStyle(.primary)
                    Spacer()
                    Text(PreviewTimecode.format(model.lastFrameTime, rate: model.frameRate, showsHours: showsHours))
                        .foregroundStyle(.secondary)
                }
                .font(.caption.monospacedDigit())
                .accessibilityHidden(true)
            }
        }
    }
}

/// Resolution, frame step, play and pause, and full screen.
struct PreviewTransport: View {
    let model: PreviewModel
    /// Lays the controls out in two rows when the pane is too narrow for the resolution and full screen buttons at
    /// the ends of the playback buttons, as in the iPad split view's preview pane.
    var compact = false
    /// Nil hides the full screen button, as in full screen.
    var onFullScreen: (() -> Void)?
    var showsResolution = true
    /// Offers the frame-annotation flow from the preview.
    var onAnnotate: (() -> Void)?

    var body: some View {
        Group {
            if compact {
                VStack(spacing: 8) {
                    HStack(spacing: 8) {
                        if showsResolution { PreviewResolutionMenu(model: model) }
                        Spacer(minLength: 0)
                        HStack(spacing: 8) {
                            annotateButton
                            fullScreenButton
                        }
                    }
                    playbackButtons
                        .frame(maxWidth: .infinity)
                }
            } else {
                HStack(spacing: 8) {
                    if showsResolution { PreviewResolutionMenu(model: model) }
                    Spacer(minLength: 0)
                    HStack(spacing: 8) {
                        annotateButton
                        fullScreenButton
                    }
                }
                // The row's height is the play button's, also when nothing sits at its ends, as in full screen.
                .frame(minHeight: 52)
                .overlay {
                    playbackButtons
                }
            }
        }
        .disabled(model.playback == nil)
    }

    @ViewBuilder
    private var fullScreenButton: some View {
        if let onFullScreen {
            Button("Full Screen", systemImage: "arrow.up.left.and.arrow.down.right", action: onFullScreen)
                .labelStyle(.iconOnly)
                .buttonStyle(.glass)
                .buttonBorderShape(.circle)
                .controlSize(.large)
                .accessibilityLabel("Full Screen")
        }
    }

    @ViewBuilder
    private var annotateButton: some View {
        if let onAnnotate {
            Button("Mark Frame", systemImage: "rectangle.dashed", action: onAnnotate)
                .labelStyle(.iconOnly)
                .buttonStyle(.glass)
                .buttonBorderShape(.circle)
                .controlSize(.large)
                .disabled(model.stream != .live || model.liveFrame == nil)
                .accessibilityLabel("Mark Frame")
        }
    }

    private var playbackButtons: some View {
        HStack(spacing: 14) {
            Button("Previous Frame", systemImage: "backward.frame.fill") {
                Task { await model.step(by: -1) }
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.glass)
            .buttonBorderShape(.circle)
            .controlSize(.large)
            .buttonRepeatBehavior(.enabled)
            .accessibilityLabel("Previous Frame")

            Button(model.isPlaying ? "Pause" : "Play", systemImage: model.isPlaying ? "pause.fill" : "play.fill") {
                Task { await model.togglePlay() }
            }
            .labelStyle(.iconOnly)
            .font(.title2)
            .buttonStyle(.glassProminent)
            .buttonBorderShape(.circle)
            .controlSize(.extraLarge)
            .contentTransition(.symbolEffect(.replace))
            .keyboardShortcut(.space, modifiers: [])
            .accessibilityLabel(model.isPlaying ? "Pause" : "Play")

            Button("Next Frame", systemImage: "forward.frame.fill") {
                Task { await model.step(by: 1) }
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.glass)
            .buttonBorderShape(.circle)
            .controlSize(.large)
            .buttonRepeatBehavior(.enabled)
            .accessibilityLabel("Next Frame")
        }
    }
}

/// The size the desktop renders the scene at.
struct PreviewResolutionMenu: View {
    let model: PreviewModel

    var body: some View {
        Menu {
            if let playback = model.playback {
                // Toggles, not a picker: a menu's picker drops each option's subtitle, which gives the size.
                Section("Resolution") {
                    ForEach(playback.resolutions, id: \.resolution) { choice in
                        Toggle(isOn: Binding(
                            get: { playback.resolution == choice.resolution },
                            set: { _ in Task { await model.setResolution(choice.resolution) } }
                        )) {
                            Text(Self.name(choice.resolution))
                            Text(verbatim: "\(choice.width) × \(choice.height)")
                        }
                    }
                }
            }
        } label: {
            Label(Self.name(model.playback?.resolution ?? .full), systemImage: "aspectratio")
                .font(.subheadline.weight(.medium))
        }
        .buttonStyle(.glass)
        .controlSize(.large)
        .accessibilityLabel("Resolution")
    }

    static func name(_ resolution: RemotePlaybackResolution) -> String {
        switch resolution {
        case .full: String(localized: "Full")
        case .half: String(localized: "Half")
        case .quarter: String(localized: "Quarter")
        }
    }
}

/// The scene's name from its path: "Main" for "Scenes/Main.scene".
enum PreviewSceneName {
    static func of(_ path: String) -> String {
        let file = path.split(separator: "/").last.map(String.init) ?? path
        return (file as NSString).deletingPathExtension
    }
}

/// The picture filling the screen. A tap shows or hides the controls; while playing they hide by themselves.
struct PreviewFullScreenView: View {
    let model: PreviewModel
    var isOffline = false
    @Environment(\.dismiss) private var dismiss
    @State private var showsControls = true
    @State private var hideTask: Task<Void, Never>?

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            PreviewStage(model: model, isOffline: isOffline)
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture { setControls(!showsControls) }
            if showsControls {
                controls
                    .transition(.opacity)
            }
        }
        .statusBarHidden(!showsControls)
        .persistentSystemOverlays(.hidden)
        .preferredColorScheme(.dark)
        .tint(BeutlTheme.accent)
        .animation(.easeOut(duration: 0.22), value: model.actionError)
        .onChange(of: model.isPlaying, initial: true) { scheduleHide() }
        // The timer may have run out during the scrub, which keeps the controls.
        .onChange(of: model.scrubPosition) { _, position in
            if position == nil { scheduleHide() }
        }
        // An error shows with the controls.
        .onChange(of: model.actionError) { _, error in
            if error != nil { setControls(true) }
        }
        .onDisappear { hideTask?.cancel() }
    }

    private var controls: some View {
        VStack {
            HStack(spacing: 10) {
                Button("Close", systemImage: "xmark") { dismiss() }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.glass)
                    .buttonBorderShape(.circle)
                    .controlSize(.large)
                if let playback = model.playback {
                    Text(PreviewSceneName.of(playback.scene))
                        .font(.headline)
                        .lineLimit(1)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .glassEffect(.regular, in: Capsule())
                }
                Spacer()
                PreviewResolutionMenu(model: model)
            }
            Spacer()
            PreviewActionError(model: model)
            VStack(spacing: 8) {
                PreviewScrubber(model: model)
                PreviewTransport(model: model, onFullScreen: nil, showsResolution: false)
            }
            .padding(.horizontal, 16)
            .padding(.top, 10)
            .padding(.bottom, 12)
            .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 26, style: .continuous))
            .frame(maxWidth: 640)
            .simultaneousGesture(TapGesture().onEnded { scheduleHide() })
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    private func setControls(_ visible: Bool) {
        withAnimation(.easeOut(duration: 0.2)) { showsControls = visible }
        scheduleHide()
    }

    /// Hides the controls three seconds after the last touch, while playing.
    private func scheduleHide() {
        hideTask?.cancel()
        guard model.isPlaying, showsControls else { return }
        hideTask = Task {
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled, model.isPlaying, model.scrubPosition == nil else { return }
            withAnimation(.easeOut(duration: 0.3)) { showsControls = false }
        }
    }
}

/// A generated picture in place of the stream, for fake data: a title card whose shapes move with the playhead, so
/// play, seek and step visibly change it.
struct PreviewPatternView: View {
    let model: PreviewModel
    let hue: Double
    let title: String

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !model.isPlaying)) { context in
            let _ = context.date
            let time = model.frameRate.time(ofFrame: model.frameRate.frame(at: model.currentPosition))
            Canvas { canvas, size in
                draw(in: &canvas, size: size, time: time)
            }
        }
        .accessibilityHidden(true)
    }

    private func draw(in canvas: inout GraphicsContext, size: CGSize, time: Double) {
        let rect = CGRect(origin: .zero, size: size)
        let deep = Color(hue: hue, saturation: 0.8, brightness: 0.32)
        let bright = Color(hue: (hue + 0.08).truncatingRemainder(dividingBy: 1), saturation: 0.7, brightness: 0.78)
        canvas.fill(Path(rect), with: .linearGradient(
            Gradient(colors: [bright, deep, .black]), startPoint: .zero,
            endPoint: CGPoint(x: size.width, y: size.height)))

        // A soft light drifting across.
        let r = size.height * 0.55
        let center = CGPoint(
            x: size.width * (0.62 + 0.18 * sin(time * 0.45)), y: size.height * (0.42 + 0.1 * cos(time * 0.6)))
        canvas.fill(
            Path(ellipseIn: CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2)),
            with: .radialGradient(
                Gradient(colors: [.white.opacity(0.35), .white.opacity(0)]), center: center, startRadius: 0,
                endRadius: r))

        // Bars sliding in, as a title animation would.
        for index in 0..<5 {
            let phase = time * 0.8 + Double(index) * 0.7
            let width = size.width * (0.18 + 0.12 * (0.5 + 0.5 * sin(phase)))
            let y = size.height * (0.16 + Double(index) * 0.035)
            let x = size.width * 0.07 + size.width * 0.04 * sin(phase * 1.3)
            canvas.fill(
                Path(roundedRect: CGRect(x: x, y: y, width: width, height: size.height * 0.012), cornerRadius: 2),
                with: .color(.white.opacity(0.22 + 0.08 * Double(index % 2))))
        }

        // The title and a lower third.
        let titleSize = max(10, size.height * 0.11)
        canvas.draw(
            Text(title).font(.system(size: titleSize, weight: .heavy)).foregroundStyle(.white),
            at: CGPoint(x: size.width * 0.07, y: size.height * 0.5), anchor: .leading)
        let barRect = CGRect(
            x: size.width * 0.07, y: size.height * 0.66, width: size.width * 0.34, height: size.height * 0.075)
        canvas.fill(Path(roundedRect: barRect, cornerRadius: size.height * 0.012), with: .color(.black.opacity(0.45)))
        canvas.fill(
            Path(CGRect(x: barRect.minX, y: barRect.minY, width: size.height * 0.008, height: barRect.height)),
            with: .color(BeutlTheme.accent))
        let caption = PreviewTimecode.format(time, rate: model.frameRate, showsHours: false)
        canvas.draw(
            Text(verbatim: "SCENE 1  ·  \(caption)")
                .font(.system(size: max(7, size.height * 0.032), weight: .semibold).monospacedDigit())
                .foregroundStyle(.white.opacity(0.9)),
            at: CGPoint(x: barRect.minX + size.height * 0.03, y: barRect.midY), anchor: .leading)

        // A progress line along the bottom.
        let progress = model.duration > 0 ? min(1, time / model.duration) : 0
        canvas.fill(
            Path(CGRect(x: 0, y: size.height - size.height * 0.008, width: size.width * progress,
                        height: size.height * 0.008)),
            with: .color(.white.opacity(0.5)))
    }
}
