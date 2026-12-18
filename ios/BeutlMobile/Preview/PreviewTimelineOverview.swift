import SwiftUI

/// Where the overview's tracks and elements sit, and what a tap on it seeks to.
///
/// The overview spans the scene, and further when an element ends after it; at zoom 1 it fits the width it is given.
/// One row per track that has elements, in the desktop's order, under a ruler.
struct TimelineOverviewLayout: Equatable {
    static let rulerHeight: CGFloat = 16
    static let rowHeight: CGFloat = 18
    static let rowSpacing: CGFloat = 3
    /// Room at both ends, so the playhead and the first bar are not cut by the edge.
    static let padding: CGFloat = 8
    static let bottomPadding: CGFloat = 6
    /// The closest zoom: this many points for a second.
    static let maxPointsPerSecond: CGFloat = 160
    /// The widest the content may grow.
    static let maxContentWidth: CGFloat = 24_000

    /// The longest scene the overview draws, and how far past its end elements may reach.
    static let maxDuration: Double = 48 * 3600
    static let maxOverrun: Double = 3600

    /// A finite value within `range`; NaN becomes its lower bound.
    static func clamp(_ value: Double, to range: ClosedRange<Double>) -> Double {
        value.isNaN ? range.lowerBound : min(max(value, range.lowerBound), range.upperBound)
    }

    /// The seconds the overview spans, from the scene's start.
    let span: Double
    let duration: Double
    let pointsPerSecond: CGFloat
    let rows: Int

    init(overview: RemoteTimelineOverview, viewportWidth: CGFloat, zoom: CGFloat = 1) {
        // The desktop's numbers are clamped, so a bad overview cannot stall the ruler or trap a conversion.
        duration = Self.clamp(overview.duration, to: 0...Self.maxDuration)
        let end = overview.tracks.flatMap(\.elements).map { Self.clamp($0.start + $0.length, to: 0...Self.maxDuration) }
            .max() ?? 0
        span = max(duration, min(end, duration + Self.maxOverrun), 1.0 / 30)
        rows = overview.tracks.count
        let fit = Self.fittingPointsPerSecond(span: span, viewportWidth: viewportWidth)
        pointsPerSecond = min(fit * max(1, zoom), Self.closestPointsPerSecond(span: span, fit: fit))
    }

    /// The zoom at which the scene fills `viewportWidth`.
    private static func fittingPointsPerSecond(span: Double, viewportWidth: CGFloat) -> CGFloat {
        max(1, viewportWidth - padding * 2) / CGFloat(span)
    }

    private static func closestPointsPerSecond(span: Double, fit: CGFloat) -> CGFloat {
        max(fit, min(maxPointsPerSecond, maxContentWidth / CGFloat(span)))
    }

    /// The highest zoom for an overview `viewportWidth` points wide; 1 fits the scene.
    static func maxZoom(overview: RemoteTimelineOverview, viewportWidth: CGFloat) -> CGFloat {
        let layout = TimelineOverviewLayout(overview: overview, viewportWidth: viewportWidth)
        let fit = fittingPointsPerSecond(span: layout.span, viewportWidth: viewportWidth)
        return closestPointsPerSecond(span: layout.span, fit: fit) / fit
    }

    static func height(rows: Int) -> CGFloat {
        rulerHeight + CGFloat(rows) * rowHeight + CGFloat(max(0, rows - 1)) * rowSpacing + bottomPadding
    }

    var contentSize: CGSize {
        CGSize(width: CGFloat(span) * pointsPerSecond + Self.padding * 2, height: Self.height(rows: rows))
    }

    func x(_ time: Double) -> CGFloat {
        Self.padding + CGFloat(time) * pointsPerSecond
    }

    func time(atX x: CGFloat) -> Double {
        Double((x - Self.padding) / pointsPerSecond)
    }

    func rowY(_ row: Int) -> CGFloat {
        Self.rulerHeight + CGFloat(row) * (Self.rowHeight + Self.rowSpacing)
    }

    /// The bar of an element on a row. A part before the scene's start is cut; a bar stays wide enough to see.
    func frame(of element: RemoteTimelineElement, row: Int) -> CGRect {
        let start = x(Self.clamp(element.start, to: 0...span))
        let end = x(Self.clamp(element.start + element.length, to: 0...span))
        return CGRect(x: start, y: rowY(row), width: max(2, end - start), height: Self.rowHeight)
    }

    /// What a tap seeks to.
    enum Target: Equatable {
        /// A bar: where its element starts.
        case element(RemoteTimelineElement)
        /// Between bars or on the ruler: that time.
        case time(Double)
    }

    /// The bar under a tap, with a little slack around narrow bars; otherwise the time under it, within the scene.
    func target(at point: CGPoint, in overview: RemoteTimelineOverview) -> Target {
        let row = Int(floor((point.y - Self.rulerHeight + Self.rowSpacing / 2) / (Self.rowHeight + Self.rowSpacing)))
        if point.y >= Self.rulerHeight, overview.tracks.indices.contains(row) {
            let hits = overview.tracks[row].elements.filter {
                frame(of: $0, row: row).insetBy(dx: -6, dy: 0).minX <= point.x
                    && point.x <= frame(of: $0, row: row).insetBy(dx: -6, dy: 0).maxX
            }
            // The bar nearest the tap, when the slack makes two neighbours both match.
            if let hit = hits.min(by: {
                distance(point.x, frame(of: $0, row: row)) < distance(point.x, frame(of: $1, row: row))
            }) {
                return .element(hit)
            }
        }
        return .time(min(max(0, time(atX: point.x)), duration))
    }

    private func distance(_ x: CGFloat, _ rect: CGRect) -> CGFloat {
        x < rect.minX ? rect.minX - x : x > rect.maxX ? x - rect.maxX : 0
    }

    /// Ruler marks at least `spacing` points apart, at round times.
    func tickStep(minimumSpacing spacing: CGFloat = 56) -> Double {
        let steps: [Double] = [1, 2, 5, 10, 15, 30, 60, 120, 300, 600, 900, 1800, 3600, 7200]
        return steps.first { CGFloat($0) * pointsPerSecond >= spacing } ?? 7200
    }
}

/// A compact, read-only view of the played scene's timeline under the player: a row per track, each element a bar in
/// its colour, and the playhead. A tap seeks to the element's start, or to the time between bars. It fills the height
/// it is given: rows keep their height, so a taller overview shows more tracks, or empty track area under them, and
/// scrolls when they do not fit. It scrolls sideways when zoomed in with a pinch, and keeps the playhead in view while
/// playing.
struct PreviewTimelineOverview: View {
    let model: PreviewModel

    /// The least height worth showing: the header, the ruler and one row.
    static let minimumHeight = headerHeight + headerSpacing + TimelineOverviewLayout.height(rows: 1)
    private static let headerHeight: CGFloat = 20
    private static let headerSpacing: CGFloat = 6

    @State private var zoom: CGFloat = 1
    @State private var pinchStartZoom: CGFloat?
    @State private var viewportWidth: CGFloat = 0
    @State private var viewportHeight: CGFloat = 0
    @State private var visibleRect: CGRect = .zero
    @State private var isInteracting = false
    @State private var position = ScrollPosition(edge: .leading)

    var body: some View {
        if let overview = model.timeline {
            VStack(alignment: .leading, spacing: Self.headerSpacing) {
                header(overview)
                tracks(overview)
            }
            .transition(.opacity)
        } else {
            Color.clear
        }
    }

    private func header(_ overview: RemoteTimelineOverview) -> some View {
        HStack(spacing: 6) {
            Text("Timeline")
                .foregroundStyle(BeutlTheme.textPrimary)
                .fontWeight(.semibold)
            if let note = PreviewModel.truncationNote(overview) {
                Label(note, systemImage: "info.circle")
                    .labelStyle(TimelineNoteLabelStyle())
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            if zoom > 1.01 {
                Button("Fit", systemImage: "arrow.left.and.right.square") {
                    withAnimation(.snappy) { zoom = 1 }
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .accessibilityLabel("Fit the Scene")
            }
        }
        .font(.caption)
        .lineLimit(1)
        .padding(.horizontal, 4)
        .frame(height: Self.headerHeight)
    }

    private func tracks(_ overview: RemoteTimelineOverview) -> some View {
        let layout = TimelineOverviewLayout(overview: overview, viewportWidth: viewportWidth, zoom: zoom)
        // At least the viewport's height, so the card has no gap under the rows and a tap below them still seeks.
        let height = max(layout.contentSize.height, viewportHeight)
        return ScrollView([.horizontal, .vertical]) {
            TimelineOverviewContent(model: model, overview: overview, layout: layout, height: height)
                .frame(width: layout.contentSize.width, height: height)
                .contentShape(Rectangle())
                .gesture(SpatialTapGesture().onEnded { tap in
                    seek(to: layout.target(at: tap.location, in: overview))
                })
        }
        .scrollIndicators(.hidden)
        .scrollPosition($position)
        .scrollBounceBehavior(.basedOnSize)
        .onScrollGeometryChange(for: CGRect.self, of: \.visibleRect) { _, rect in visibleRect = rect }
        .onScrollPhaseChange { _, phase in isInteracting = phase != .idle }
        .onGeometryChange(for: CGSize.self, of: \.size) { size in
            viewportWidth = size.width
            viewportHeight = size.height
        }
        .simultaneousGesture(
            MagnifyGesture()
                .onChanged { value in
                    let start = pinchStartZoom ?? zoom
                    pinchStartZoom = start
                    let limit = TimelineOverviewLayout.maxZoom(overview: overview, viewportWidth: viewportWidth)
                    zoom = min(max(1, start * value.magnification), limit)
                }
                .onEnded { _ in pinchStartZoom = nil }
        )
        .onChange(of: zoom) { old, new in
            keepPlayheadInPlace(overview: overview, from: old, to: new)
        }
        .frame(maxHeight: .infinity)
        .background(BeutlTheme.surface, in: .rect(cornerRadius: BeutlTheme.Radius.large, style: .continuous))
        .clipShape(.rect(cornerRadius: BeutlTheme.Radius.large, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: BeutlTheme.Radius.large, style: .continuous)
                .strokeBorder(BeutlTheme.border)
        }
        .task(id: overview.scene) { await followPlayhead(overview: overview) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Timeline")
        .accessibilityValue(Self.accessibilityValue(overview))
    }

    private func seek(to target: TimelineOverviewLayout.Target) {
        switch target {
        case .element(let element):
            Task { await model.seek(toElement: element) }
        case .time(let time):
            Task { await model.seek(to: time) }
        }
    }

    /// Zooming keeps the playhead where it was on screen, or brings it into view.
    private func keepPlayheadInPlace(overview: RemoteTimelineOverview, from old: CGFloat, to new: CGFloat) {
        let time = model.currentPosition
        let before = TimelineOverviewLayout(overview: overview, viewportWidth: viewportWidth, zoom: old)
        let after = TimelineOverviewLayout(overview: overview, viewportWidth: viewportWidth, zoom: new)
        var onScreen = before.x(time) - visibleRect.minX
        if onScreen < 0 || onScreen > visibleRect.width { onScreen = visibleRect.width * 0.3 }
        position.scrollTo(point: CGPoint(x: max(0, after.x(time) - onScreen), y: visibleRect.minY))
    }

    /// While playing, or after a seek, scrolls the playhead back into view when it leaves it, unless the overview is
    /// being touched.
    private func followPlayhead(overview: RemoteTimelineOverview) async {
        while !Task.isCancelled {
            if !isInteracting, visibleRect.width > 0 {
                // The latest overview of this scene, so the mapping matches the rendered one after an edit.
                let current = model.timeline.flatMap { $0.scene == overview.scene ? $0 : nil } ?? overview
                let layout = TimelineOverviewLayout(overview: current, viewportWidth: viewportWidth, zoom: zoom)
                let x = layout.x(model.currentPosition)
                if x < visibleRect.minX + 4 || x > visibleRect.maxX - 12 {
                    let target = max(0, x - visibleRect.width * 0.15)
                    withAnimation(.easeInOut(duration: 0.35)) {
                        position.scrollTo(point: CGPoint(x: target, y: visibleRect.minY))
                    }
                }
            }
            try? await Task.sleep(for: .milliseconds(model.isPlaying ? 150 : 400))
        }
    }

    static func accessibilityValue(_ overview: RemoteTimelineOverview) -> String {
        let count = overview.tracks.reduce(0) { $0 + $1.elements.count }
        let tracks = String(localized: "\(overview.tracks.count) tracks")
        let elements = String(localized: "\(count) elements")
        return [tracks, elements, PreviewModel.truncationNote(overview)].compactMap(\.self).joined(separator: ", ")
    }
}

/// The ruler, the bars and the playhead, at the layout's size.
private struct TimelineOverviewContent: View {
    let model: PreviewModel
    let overview: RemoteTimelineOverview
    let layout: TimelineOverviewLayout
    /// The content's height: the rows', or more to fill the card.
    let height: CGFloat

    var body: some View {
        ZStack(alignment: .topLeading) {
            TimelineOverviewRuler(layout: layout, frameRate: model.frameRate)
            ForEach(Array(overview.tracks.enumerated()), id: \.offset) { row, track in
                ForEach(track.elements, id: \.id) { element in
                    TimelineElementBar(element: element)
                        .frame(width: layout.frame(of: element, row: row).width, height: TimelineOverviewLayout.rowHeight)
                        .offset(x: layout.frame(of: element, row: row).minX, y: layout.rowY(row))
                }
            }
            TimelineOverviewPlayhead(model: model, layout: layout, height: height)
        }
        .frame(width: layout.contentSize.width, height: height, alignment: .topLeading)
    }
}

/// Times along the top, at round steps for the zoom.
private struct TimelineOverviewRuler: View {
    let layout: TimelineOverviewLayout
    let frameRate: PreviewFrameRate

    var body: some View {
        let step = layout.tickStep()
        Canvas { context, size in
            var time = 0.0
            while time <= layout.span + 0.0001 {
                let x = layout.x(time)
                context.fill(
                    Path(CGRect(x: x, y: TimelineOverviewLayout.rulerHeight - 5, width: 1, height: 5)),
                    with: .color(BeutlTheme.textTertiary))
                // A label that would run past the end is left out; its mark stays.
                let label = context.resolve(
                    Text(Self.label(time))
                        .font(.system(size: 9, weight: .medium).monospacedDigit())
                        .foregroundStyle(BeutlTheme.textTertiary))
                if x + 3 + label.measure(in: size).width <= size.width {
                    context.draw(label, at: CGPoint(x: x + 3, y: 1), anchor: .topLeading)
                }
                time += step
            }
            // Fine marks between the labelled ones.
            let minor = step / 5
            if CGFloat(minor) * layout.pointsPerSecond >= 6 {
                var fine = minor
                while fine < layout.span {
                    if fine.truncatingRemainder(dividingBy: step) > minor / 2,
                       step - fine.truncatingRemainder(dividingBy: step) > minor / 2
                    {
                        context.fill(
                            Path(CGRect(x: layout.x(fine), y: TimelineOverviewLayout.rulerHeight - 3, width: 1,
                                        height: 3)),
                            with: .color(BeutlTheme.stroke))
                    }
                    fine += minor
                }
            }
        }
        .frame(width: layout.contentSize.width, height: TimelineOverviewLayout.rulerHeight)
        .accessibilityHidden(true)
    }

    /// "0:05", "12:30", "1:02:00".
    static func label(_ time: Double) -> String {
        let total = Int(time.rounded())
        let (h, m, s) = (total / 3600, total / 60 % 60, total % 60)
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }
}

/// An element: a bar in its colour with its name, dimmed when it is turned off.
private struct TimelineElementBar: View {
    let element: RemoteTimelineElement

    var body: some View {
        let color = Color(timelineHex: element.color) ?? BeutlTheme.textTertiary
        RoundedRectangle(cornerRadius: 4, style: .continuous)
            .fill(color.opacity(element.isEnabled ? 0.78 : 0.22))
            .overlay {
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .strokeBorder(color.opacity(element.isEnabled ? 1 : 0.45), lineWidth: 0.75)
            }
            .overlay(alignment: .leading) {
                GeometryReader { proxy in
                    // The name where it has room for a few letters, else the kind's symbol alone.
                    if proxy.size.width >= 18 {
                        HStack(spacing: 3) {
                            Image(systemName: Self.symbol(element.kind))
                                .font(.system(size: 8, weight: .semibold))
                            if proxy.size.width >= 50 {
                                Text(element.name.isEmpty ? Self.kindName(element.kind) : element.name)
                                    .font(.system(size: 10, weight: .medium))
                                    .strikethrough(!element.isEnabled)
                            }
                        }
                        .foregroundStyle(.white.opacity(element.isEnabled ? 0.95 : 0.5))
                        .lineLimit(1)
                        .padding(.horizontal, 5)
                        .frame(width: proxy.size.width, height: proxy.size.height, alignment: .leading)
                    }
                }
            }
    }

    static func symbol(_ kind: RemoteTimelineElementKind) -> String {
        switch kind {
        case .video: "film"
        case .audio: "waveform"
        case .image: "photo"
        case .text: "textformat"
        case .shape: "square.on.circle"
        case .group: "square.stack.3d.up"
        case .scene: "rectangle.stack"
        case .other: "circle.dashed"
        }
    }

    static func kindName(_ kind: RemoteTimelineElementKind) -> String {
        switch kind {
        case .video: String(localized: "Video")
        case .audio: String(localized: "Audio")
        case .image: String(localized: "Image")
        case .text: String(localized: "Text")
        case .shape: String(localized: "Shape")
        case .group: String(localized: "Group")
        case .scene: String(localized: "Scene")
        case .other: String(localized: "Element")
        }
    }
}

/// The phone's playhead, moved on in real time while playing.
private struct TimelineOverviewPlayhead: View {
    let model: PreviewModel
    let layout: TimelineOverviewLayout
    let height: CGFloat

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !model.isPlaying || model.scrubPosition != nil)) {
            context in
            let _ = context.date
            let x = layout.x(model.currentPosition)
            ZStack(alignment: .top) {
                Rectangle()
                    .fill(BeutlTheme.accent)
                    .frame(width: 1.5, height: height)
                UnevenRoundedRectangle(bottomLeadingRadius: 3, bottomTrailingRadius: 3, style: .continuous)
                    .fill(BeutlTheme.accent)
                    .frame(width: 9, height: 7)
            }
            .offset(x: x - 4.5)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

private struct TimelineNoteLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 3) {
            configuration.icon.imageScale(.small)
            configuration.title
        }
    }
}

extension Color {
    /// "#RRGGBB", as the desktop sends an element's colour; nil for anything else.
    init?(timelineHex string: String) {
        var hex = string.trimmingCharacters(in: .whitespaces)
        if hex.hasPrefix("#") { hex.removeFirst() }
        guard hex.count == 6, let value = UInt32(hex, radix: 16) else { return nil }
        self.init(hex: value)
    }
}
