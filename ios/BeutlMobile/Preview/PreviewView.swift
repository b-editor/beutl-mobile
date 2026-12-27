import SwiftUI

/// The project's full preview: the player, the scrubber, the transport with its tools, then the timeline overview
/// filling the space down to `composer`, the agent's composer. On a phone it opens from the stage over the
/// conversation; on an iPad it is the pane beside the agent, with no composer of its own.
///
/// With the keyboard up the composer rises with it and the timeline gives up its room; the player keeps its size.
struct PreviewView<Composer: View>: View {
    let model: PreviewModel
    /// The project's thumbnail or the stream's latest frame, shown until the stream draws.
    var still: UIImage?
    /// The desktop is offline: this shows a cached project, so the stream cannot run.
    var isOffline = false
    /// The frame annotation, when the project screen offers it.
    var annotation: PreviewFrameAnnotation?
    var onAnnotate: (() -> Void)?
    var onAnnotationDone: ((RemoteFrameAttachment?) -> Void)?
    /// Whether the bottom composer is shown; false beside the agent on iPad, which has its own composer.
    var showsComposer = true
    private let composer: Composer
    @State private var isFullScreen: Bool
    /// The height left for the timeline overview.
    @State private var timelineRoom: CGFloat = 0
    @State private var contentSize: CGSize = .zero
    /// The scrubber's and the transport's height, which the player leaves room for.
    @State private var controlsHeight: CGFloat = 0
    @Environment(\.horizontalSizeClass) private var sizeClass

    init(
        model: PreviewModel, still: UIImage? = nil, startsFullScreen: Bool = false, showsComposer: Bool = true,
        isOffline: Bool = false, annotation: PreviewFrameAnnotation? = nil, onAnnotate: (() -> Void)? = nil,
        onAnnotationDone: ((RemoteFrameAttachment?) -> Void)? = nil,
        @ViewBuilder composer: () -> Composer
    ) {
        self.model = model
        self.still = still
        self.composer = composer()
        self.isOffline = isOffline
        self.annotation = annotation
        self.onAnnotate = onAnnotate
        self.onAnnotationDone = onAnnotationDone
        self.showsComposer = showsComposer
        _isFullScreen = State(initialValue: startsFullScreen)
    }

    /// The player at the scene's aspect ratio across the width, no taller than about half the pane, so a tall scene
    /// leaves room for the controls under it, and no taller than what the controls leave on a short screen.
    private var playerSize: CGSize {
        guard contentSize.width > 0 else { return .zero }
        let aspect = max(model.aspectRatio, 0.1)
        var maxHeight = CGFloat.infinity
        if contentSize.height > 0 {
            // The spacing above the controls and above the timeline's room, which can shrink to nothing.
            maxHeight = min(contentSize.height * 0.52, contentSize.height - controlsHeight - Self.spacing * 2)
        }
        let width = max(0, min(contentSize.width, maxHeight * aspect))
        return CGSize(width: width, height: width / aspect)
    }

    private static var spacing: CGFloat { 14 }

    var body: some View {
        VStack(spacing: Self.spacing) {
            if let annotation, annotation.isEditing, !isOffline {
                PreviewFrameAnnotationEditor(annotation: annotation) { attachment in
                    onAnnotationDone?(attachment)
                    if attachment != nil { annotation.isEditing = false }
                }
                Spacer(minLength: 0)
            } else {
                PreviewPlayer(model: model, still: still, isOffline: isOffline)
                    .frame(width: playerSize.width, height: playerSize.height)
                    .frame(maxWidth: .infinity)
                VStack(spacing: 6) {
                    PreviewScrubber(model: model)
                    PreviewTransport(
                        model: model, compact: contentSize.width > 0 && contentSize.width < 360,
                        onFullScreen: { isFullScreen = true }, onAnnotate: onAnnotate)
                }
                .onGeometryChange(for: CGFloat.self, of: \.size.height) { controlsHeight = $0 }
                PreviewActionError(model: model)
                // Room that can shrink to nothing, so the keyboard takes it from the timeline and not from the
                // player. The timeline fills it, and leaves it while it is too short for one row.
                Color.clear
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .onGeometryChange(for: CGFloat.self, of: \.size.height) { timelineRoom = $0 }
                    .overlay(alignment: .top) {
                        if timelineRoom >= PreviewTimelineOverview.minimumHeight {
                            PreviewTimelineOverview(model: model)
                                .frame(maxHeight: .infinity, alignment: .top)
                        }
                    }
            }
        }
        .animation(BeutlTheme.appear, value: model.actionError)
        .animation(BeutlTheme.appear, value: model.timeline?.scene)
        .onGeometryChange(for: CGSize.self, of: \.size) { contentSize = $0 }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if showsComposer {
                composer
                    .padding(.top, 10)
                    .padding(.bottom, 6)
            }
        }
        .padding(.horizontal, sizeClass == .regular ? 20 : 14)
        .padding(.top, 8)
        .frame(maxWidth: 1000)
        .frame(maxWidth: .infinity)
        .fullScreenCover(isPresented: $isFullScreen) {
            PreviewFullScreenView(model: model, still: still, isOffline: isOffline)
        }
    }
}

/// The player: the picture in its scene's aspect ratio, with what the stream is doing over it.
struct PreviewPlayer: View {
    let model: PreviewModel
    var still: UIImage?
    var isOffline = false

    var body: some View {
        PreviewStage(model: model, still: still, isOffline: isOffline)
            .clipShape(.rect(cornerRadius: BeutlTheme.Radius.large, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: BeutlTheme.Radius.large, style: .continuous)
                    .strokeBorder(BeutlTheme.borderStrong)
            }
    }
}

/// The picture in its scene's aspect ratio, with what the stream is doing over it.
struct PreviewStage: View {
    let model: PreviewModel
    var still: UIImage?
    var showsStatus = true
    var isOffline = false

    var body: some View {
        StagePicture(preview: model, still: still ?? model.liveFrame, fillsLetterbox: false)
            .overlay {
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
                status(symbol: "moon.zzz.fill", text: String(localized: "Desktop is offline. Preview is unavailable."))
            } else if case .failed(let message) = model.loadState {
                failure(message)
            } else if case .failed(let message) = model.stream {
                failure(message)
            } else if model.loadState == .loading || model.stream == .connecting {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                        .tint(.white)
                    Text("Connecting to the desktop…")
                }
                .font(.footnote.weight(.medium))
                .foregroundStyle(.white)
                .padding(.horizontal, 14)
                .frame(height: 36)
                .glassEffect(.regular, in: .capsule)
            }
        }
        .padding(16)
        .animation(.easeOut(duration: 0.2), value: model.stream)
    }

    private func status(symbol: String, text: String) -> some View {
        VStack(spacing: 8) {
            Image(systemName: symbol)
                .font(.title2)
                .foregroundStyle(.white.opacity(0.75))
            Text(text)
                .font(.footnote.weight(.medium))
                .multilineTextAlignment(.center)
                .foregroundStyle(.white.opacity(0.9))
        }
        .padding(16)
        .background(.black.opacity(0.45), in: .rect(cornerRadius: BeutlTheme.Radius.medium, style: .continuous))
    }

    private func failure(_ message: String) -> some View {
        VStack(spacing: 10) {
            Image(systemName: "play.slash.fill")
                .font(.title2)
                .foregroundStyle(.white.opacity(0.75))
            Text(message)
                .font(.footnote.weight(.medium))
                .multilineTextAlignment(.center)
                .foregroundStyle(.white.opacity(0.9))
            Button("Try Again") { model.tryAgain() }
                .buttonStyle(.beutl(.secondary, size: .compact))
        }
        .padding(16)
        .frame(maxWidth: 320)
        .background(.black.opacity(0.45), in: .rect(cornerRadius: BeutlTheme.Radius.medium, style: .continuous))
    }
}

/// Why the last playback action failed, until it is put away.
struct PreviewActionError: View {
    let model: PreviewModel

    var body: some View {
        if let error = model.actionError {
            StatusCapsule(text: error, symbol: "exclamationmark.circle.fill", tint: BeutlTheme.danger,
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
            VStack(spacing: 2) {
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
                        .foregroundStyle(BeutlTheme.textPrimary)
                    Spacer()
                    if model.playback != nil {
                        Text(model.frameRate.label)
                            .foregroundStyle(BeutlTheme.textTertiary)
                    }
                    Spacer()
                    Text(PreviewTimecode.format(model.lastFrameTime, rate: model.frameRate, showsHours: showsHours))
                        .foregroundStyle(BeutlTheme.textSecondary)
                }
                .font(.caption.weight(.medium).monospacedDigit())
                .accessibilityHidden(true)
            }
        }
    }
}

/// Frame step, play and pause in the middle; the resolution on the leading side; marking a frame and full screen on
/// the trailing side. The playback buttons stay in the centre, also with nothing on a side.
struct PreviewTransport: View {
    let model: PreviewModel
    /// Puts the tools on a row of their own when the pane is too narrow for them beside the playback buttons, as in
    /// the iPad split view's preview pane.
    var compact = false
    /// Nil hides the full screen button, as in full screen.
    var onFullScreen: (() -> Void)?
    var showsResolution = true
    /// Offers the frame-annotation flow from the preview.
    var onAnnotate: (() -> Void)?

    var body: some View {
        Group {
            if compact {
                VStack(spacing: 10) {
                    HStack(spacing: 10) {
                        leading
                        Spacer(minLength: 0)
                        trailing
                    }
                    playbackButtons
                }
            } else {
                // Each side keeps its half of the room, 81 pt in the narrowest row of 360 pt. A wider one would push the
                // playback buttons off the centre.
                HStack(spacing: 8) {
                    leading
                        .frame(maxWidth: .infinity, alignment: .leading)
                    playbackButtons
                        .fixedSize()
                    trailing
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
            }
        }
        .disabled(model.playback == nil)
    }

    // Both sides are stacks even when they are empty: a frame around no view takes no room, and the playback buttons
    // would move to that edge.
    private var leading: some View {
        HStack {
            if showsResolution {
                PreviewResolutionMenu(model: model)
            }
        }
    }

    private var trailing: some View {
        HStack {
            if onAnnotate != nil || onFullScreen != nil {
                HStack(spacing: 0) {
                    if let onAnnotate {
                        tool("Mark Frame", systemImage: "viewfinder", action: onAnnotate)
                            .disabled(model.stream != .live || model.liveFrame == nil)
                    }
                    if let onFullScreen {
                        tool("Full Screen", systemImage: "arrow.up.left.and.arrow.down.right", action: onFullScreen)
                    }
                }
                // A tool on its own is a circle.
                .frame(minWidth: 42)
                .fixedSize()
                .glassEffect(.regular.interactive(), in: .capsule)
            }
        }
        .buttonStyle(.plain)
        .foregroundStyle(BeutlTheme.textPrimary)
    }

    private func tool(_ name: LocalizedStringKey, systemImage: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(name, systemImage: systemImage)
                .labelStyle(.iconOnly)
                .font(.system(size: 15, weight: .semibold))
                .frame(width: 40, height: 42)
                .contentShape(.rect)
        }
    }

    private var playbackButtons: some View {
        HStack(spacing: 14) {
            Button("Previous Frame", systemImage: "backward.frame.fill") {
                Task { await model.step(by: -1) }
            }
            .labelStyle(.iconOnly)
            .font(.system(size: 17, weight: .semibold))
            .frame(width: 46, height: 46)
            .glassEffect(.regular.interactive(), in: .circle)
            .buttonRepeatBehavior(.enabled)
            .accessibilityLabel("Previous Frame")

            Button(model.isPlaying ? "Pause" : "Play", systemImage: model.isPlaying ? "pause.fill" : "play.fill") {
                Task { await model.togglePlay() }
            }
            .labelStyle(.iconOnly)
            .font(.system(size: 24, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: 62, height: 62)
            .background(BeutlTheme.accent, in: .circle)
            .shadow(color: BeutlTheme.accent.opacity(0.45), radius: 14, y: 4)
            .contentTransition(.symbolEffect(.replace))
            .keyboardShortcut(.space, modifiers: [])
            .accessibilityLabel(model.isPlaying ? "Pause" : "Play")

            Button("Next Frame", systemImage: "forward.frame.fill") {
                Task { await model.step(by: 1) }
            }
            .labelStyle(.iconOnly)
            .font(.system(size: 17, weight: .semibold))
            .frame(width: 46, height: 46)
            .glassEffect(.regular.interactive(), in: .circle)
            .buttonRepeatBehavior(.enabled)
            .accessibilityLabel("Next Frame")
        }
        .buttonStyle(.plain)
        .foregroundStyle(BeutlTheme.textPrimary)
    }
}

/// Turns the preview's sound off and on. While the stream has none, it only shows that.
struct PreviewMuteButton: View {
    let model: PreviewModel
    /// The side of the button's square; nil for the toolbar's own size.
    var size: CGFloat?

    var body: some View {
        Button {
            model.setMuted(!model.isMuted)
        } label: {
            Image(systemName: model.isSilent ? "speaker.slash" : "speaker.wave.2")
                .contentTransition(.symbolEffect(.replace))
                .frame(width: size, height: size)
                .contentShape(.rect)
        }
        .disabled(model.lacksSound)
        .accessibilityLabel(model.isSilent ? "Unmute" : "Mute")
    }
}

/// The size the desktop renders the scene at, and how much data its stream may use.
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
            Section("Data Use") {
                ForEach(PreviewDataUse.allCases, id: \.self) { use in
                    Toggle(isOn: Binding(get: { model.dataUse == use }, set: { _ in model.setDataUse(use) })) {
                        Text(Self.name(use))
                        Text(Self.detail(use))
                    }
                }
            }
        } label: {
            PreviewResolutionLabel(resolution: model.playback?.resolution ?? .full)
        }
        .accessibilityLabel("Resolution")
        .accessibilityValue(Self.name(model.playback?.resolution ?? .full))
    }

    static func name(_ resolution: RemotePlaybackResolution) -> String {
        switch resolution {
        case .full: String(localized: "Full")
        case .half: String(localized: "Half (1/2)")
        case .quarter: String(localized: "Quarter (1/4)")
        }
    }

    static func name(_ use: PreviewDataUse) -> String {
        switch use {
        case .automatic: String(localized: "Automatic")
        case .full: String(localized: "Always Full Quality")
        case .saving: String(localized: "Always Save Data")
        }
    }

    static func detail(_ use: PreviewDataUse) -> String {
        switch use {
        case .automatic: String(localized: "Less on mobile networks")
        case .full: String(localized: "Up to 60 MB a minute while playing")
        case .saving: String(localized: "Up to 16 MB a minute while playing")
        }
    }
}

/// The resolution menu's button. An iPhone held upright has little room for it beside the playback buttons, so it shows
/// a fraction, or the word for the full size where that fits: one line in every language and text size.
struct PreviewResolutionLabel: View {
    let resolution: RemotePlaybackResolution

    var body: some View {
        HStack(spacing: 5) {
            ViewThatFits(in: .horizontal) {
                switch resolution {
                case .full:
                    Text("Full")
                    Text(verbatim: "1/1")
                case .half: Text(verbatim: "1/2")
                case .quarter: Text(verbatim: "1/4")
                }
            }
            .lineLimit(1)
            .minimumScaleFactor(0.5)
            Image(systemName: "chevron.up.chevron.down")
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(BeutlTheme.textSecondary)
        }
        .font(.subheadline.weight(.semibold))
        .foregroundStyle(BeutlTheme.textPrimary)
        .padding(.horizontal, 14)
        .frame(height: 42)
        .glassEffect(.regular.interactive(), in: .capsule)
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
    var still: UIImage?
    var isOffline = false
    @Environment(\.dismiss) private var dismiss
    @State private var showsControls = true
    @State private var hideTask: Task<Void, Never>?

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            PreviewStage(model: model, still: still, isOffline: isOffline)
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
        .onChange(of: model.isMuted) { scheduleHide() }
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
                    .font(.system(size: 15, weight: .semibold))
                    .frame(width: 44, height: 44)
                    .glassEffect(.regular.interactive(), in: .circle)
                    .buttonStyle(.plain)
                    .accessibilityLabel("Close")
                if let playback = model.playback {
                    Text(PreviewSceneName.of(playback.scene))
                        .font(.headline)
                        .lineLimit(1)
                        .padding(.horizontal, 16)
                        .frame(height: 44)
                        .glassEffect(.regular, in: Capsule())
                }
                Spacer()
                PreviewMuteButton(model: model, size: 44)
                    .symbolVariant(.fill)
                    .font(.system(size: 15, weight: .semibold))
                    .glassEffect(.regular.interactive(), in: .circle)
                    .buttonStyle(.plain)
                PreviewResolutionMenu(model: model)
            }
            Spacer()
            PreviewActionError(model: model)
            VStack(spacing: 10) {
                PreviewScrubber(model: model)
                PreviewTransport(model: model, onFullScreen: nil, showsResolution: false)
            }
            .padding(.horizontal, 18)
            .padding(.top, 12)
            .padding(.bottom, 14)
            .glassEffect(.regular, in: .rect(cornerRadius: BeutlTheme.Radius.extraLarge, style: .continuous))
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
            PreviewPatternFrame(
                hue: hue, title: title, time: model.frameRate.time(ofFrame: model.frameRate.frame(at: model.currentPosition)),
                duration: model.duration, frameRate: model.frameRate)
        }
        .accessibilityHidden(true)
    }
}

/// One frame of the generated picture.
struct PreviewPatternFrame: View {
    let hue: Double
    let title: String
    let time: Double
    let duration: Double
    let frameRate: PreviewFrameRate

    var body: some View {
        Canvas { canvas, size in
            draw(in: &canvas, size: size)
        }
    }

    private func draw(in canvas: inout GraphicsContext, size: CGSize) {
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

        // The title and a lower third. In a tall scene the text goes by the width, so that it fits.
        let textScale = min(size.height, size.width * 9 / 16)
        let titleSize = max(10, textScale * 0.11)
        canvas.draw(
            Text(title).font(.system(size: titleSize, weight: .heavy)).foregroundStyle(.white),
            at: CGPoint(x: size.width * 0.07, y: size.height * 0.5), anchor: .leading)
        let barRect = CGRect(
            x: size.width * 0.07, y: size.height * 0.66, width: size.width * 0.34, height: size.height * 0.075)
        canvas.fill(Path(roundedRect: barRect, cornerRadius: size.height * 0.012), with: .color(.black.opacity(0.45)))
        canvas.fill(
            Path(CGRect(x: barRect.minX, y: barRect.minY, width: size.height * 0.008, height: barRect.height)),
            with: .color(BeutlTheme.accent))
        let caption = PreviewTimecode.format(time, rate: frameRate, showsHours: false)
        canvas.draw(
            Text(verbatim: "SCENE 1  ·  \(caption)")
                .font(.system(size: max(7, textScale * 0.032), weight: .semibold).monospacedDigit())
                .foregroundStyle(.white.opacity(0.9)),
            at: CGPoint(x: barRect.minX + size.height * 0.03, y: barRect.midY), anchor: .leading)

        // A progress line along the bottom.
        let progress = duration > 0 ? min(1, time / duration) : 0
        canvas.fill(
            Path(CGRect(x: 0, y: size.height - size.height * 0.008, width: size.width * progress,
                        height: size.height * 0.008)),
            with: .color(.white.opacity(0.5)))
    }
}
