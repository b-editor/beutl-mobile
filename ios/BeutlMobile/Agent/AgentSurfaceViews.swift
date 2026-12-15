import SwiftUI
import UIKit

/// The scene frame rate that form duration fields read and write timecodes with.
struct AgentFrameRateKey: EnvironmentKey {
    static let defaultValue = PreviewFrameRate("30/1")
}

extension EnvironmentValues {
    var agentFrameRate: PreviewFrameRate {
        get { self[AgentFrameRateKey.self] }
        set { self[AgentFrameRateKey.self] = newValue }
    }
}

// MARK: - Card

/// A Generative UI card from the desktop agent, drawn with native controls. Choices and form answers reach the desktop
/// through `threads/respondSurface`; local images and live editors name their desktop-only side instead of faking it.
struct AgentSurfaceCardView: View {
    let card: AgentSurfaceCard
    let model: AgentThreadModel

    var body: some View {
        if let surface = card.surface {
            loaded(surface)
        } else if card.loadFailed {
            VStack(alignment: .leading, spacing: 8) {
                Label("Card could not be loaded", systemImage: "exclamationmark.triangle")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(AgentPalette.muted)
                Button("Try Again") {
                    Task { await model.retrySurface(card) }
                }
                .buttonStyle(SurfacePillButtonStyle(primary: false))
            }
            .surfaceCardBackground()
        } else if card.needsFetch {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Loading card…").font(.subheadline).foregroundStyle(AgentPalette.muted)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .surfaceCardBackground()
            .task(id: card.stateKey) {
                guard card.needsFetch, !card.loadFailed else { return }
                await model.loadSurface(card)
            }
        }
    }

    private func loaded(_ surface: AgentUiSurface) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(surface.title)
                        .font(.headline.weight(.bold))
                        .foregroundStyle(BeutlTheme.textPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    if let badge = surface.badge, !badge.isEmpty {
                        Text(badge)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(AgentPalette.muted)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Color.white.opacity(0.07), in: .capsule)
                    }
                }
                if let subtitle = surface.subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.subheadline)
                        .foregroundStyle(AgentPalette.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            AgentSurfaceNodeView(node: surface.body, card: card, model: model, surface: surface)
            if !surface.actions.isEmpty {
                AgentSurfaceFlowLayout(spacing: 8) {
                    ForEach(Array(surface.actions.enumerated()), id: \.offset) { _, action in
                        AgentSurfaceActionButton(card: card, model: model, action: action)
                    }
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .surfaceCardBackground()
    }
}

private extension View {
    func surfaceCardBackground() -> some View {
        padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(AgentPalette.surface, in: .rect(cornerRadius: 20, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .strokeBorder(AgentPalette.borderSubtle)
            }
    }
}

// MARK: - Nodes

struct AgentSurfaceNodeView: View {
    let node: AgentUiNode
    let card: AgentSurfaceCard
    let model: AgentThreadModel
    let surface: AgentUiSurface
    @Environment(\.agentFrameRate) private var frameRate

    var body: some View {
        switch node {
        case .stack(let children, let orientation, let spacing):
            if orientation == .horizontal {
                AgentSurfaceFlowLayout(spacing: CGFloat(spacing)) {
                    ForEach(Array(children.enumerated()), id: \.offset) { _, child in
                        AgentSurfaceNodeView(node: child, card: card, model: model, surface: surface)
                    }
                }
            } else {
                VStack(alignment: .leading, spacing: CGFloat(spacing)) {
                    ForEach(Array(children.enumerated()), id: \.offset) { _, child in
                        AgentSurfaceNodeView(node: child, card: card, model: model, surface: surface)
                    }
                }
            }
        case .text(let text, let tone):
            Text(text)
                .font(toneFont(tone))
                .foregroundStyle(toneColor(tone))
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        case .metrics(let items):
            LazyVGrid(
                columns: [GridItem(.adaptive(minimum: 104), spacing: 12, alignment: .topLeading)],
                alignment: .leading, spacing: 12)
            {
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.label)
                            .font(.caption)
                            .foregroundStyle(AgentPalette.muted)
                            .lineLimit(2)
                        Text(item.value)
                            .font(.headline.weight(.semibold))
                            .foregroundStyle(BeutlTheme.textPrimary)
                            .fixedSize(horizontal: false, vertical: true)
                        if let detail = item.detail, !detail.isEmpty {
                            Text(detail)
                                .font(.caption2)
                                .foregroundStyle(AgentPalette.subtle)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        case .callout(let message, let severity, let title):
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: severitySymbol(severity))
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(severityColor(severity))
                    .padding(.top, 1)
                VStack(alignment: .leading, spacing: 2) {
                    if let title, !title.isEmpty {
                        Text(title)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(BeutlTheme.textPrimary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Text(message)
                        .font(.subheadline)
                        .foregroundStyle(severity == .info ? AgentPalette.muted : BeutlTheme.textPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(severityBackground(severity), in: .rect(cornerRadius: 10, style: .continuous))
        case .actionList(let items):
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                    if index > 0 {
                        Rectangle().fill(AgentPalette.border).frame(height: 1).padding(.vertical, 8)
                    }
                    VStack(alignment: .leading, spacing: 5) {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(item.title)
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(BeutlTheme.textPrimary)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 0)
                            if let badge = item.badge, !badge.isEmpty {
                                Text(badge)
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(AgentPalette.muted)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Color.white.opacity(0.07), in: .capsule)
                            }
                        }
                        if let detail = item.detail, !detail.isEmpty {
                            Text(detail)
                                .font(.caption)
                                .foregroundStyle(AgentPalette.muted)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        if let action = item.action {
                            AgentSurfaceActionButton(card: card, model: model, action: action, compact: true)
                        }
                    }
                }
            }
        case .divider:
            Rectangle().fill(AgentPalette.border).frame(height: 1).padding(.vertical, 2)
        case .propertyEditor(let targets):
            AgentSurfacePropertyEditorView(targets: targets)
        case .optionGallery(let options):
            AgentSurfaceOptionGalleryView(options: options, card: card, model: model, surface: surface)
        case .compare(let before, let after, let mode):
            AgentSurfaceCompareView(before: before, after: after, mode: mode)
        case .easing(let preset, let spline, let target, let label):
            AgentSurfaceEasingView(preset: preset, spline: spline, target: target, label: label)
        case .form(let form):
            AgentSurfaceFormView(form: form, card: card, model: model, surfaceTitle: surface.title, frameRate: frameRate)
        case .tool(let toolId, let label, _):
            AgentSurfaceToolView(toolId: toolId, label: label)
        }
    }

    private func toneFont(_ tone: AgentUiTextTone) -> Font {
        switch tone {
        case .heading: .headline.weight(.semibold)
        case .standard: .subheadline
        case .secondary: .subheadline
        case .caption: .caption
        }
    }

    private func toneColor(_ tone: AgentUiTextTone) -> Color {
        switch tone {
        case .heading, .standard: BeutlTheme.textPrimary
        case .secondary: AgentPalette.muted
        case .caption: AgentPalette.muted
        }
    }

    private func severitySymbol(_ severity: AgentUiSeverity) -> String {
        switch severity {
        case .info: "info.circle"
        case .success: "checkmark.circle"
        case .warning: "exclamationmark.triangle"
        case .error: "xmark.octagon"
        }
    }

    private func severityColor(_ severity: AgentUiSeverity) -> Color {
        switch severity {
        case .info: AgentPalette.muted
        case .success: BeutlTheme.online
        case .warning: BeutlTheme.warning
        case .error: BeutlTheme.missing
        }
    }

    private func severityBackground(_ severity: AgentUiSeverity) -> Color {
        switch severity {
        case .info: .clear
        case .success: BeutlTheme.online.opacity(0.12)
        case .warning: BeutlTheme.warning.opacity(0.12)
        case .error: BeutlTheme.missing.opacity(0.12)
        }
    }
}

// MARK: - Shared controls

/// A primary filled action or a secondary outlined one. Copy actions copy locally and say so briefly.
struct AgentSurfaceActionButton: View {
    let card: AgentSurfaceCard
    let model: AgentThreadModel
    let action: AgentUiAction
    var compact = false
    @State private var busy = false
    @State private var copied = false

    var body: some View {
        Button {
            switch action {
            case .copy(_, let text, _):
                UIPasteboard.general.string = text
                copied = true
                Task {
                    try? await Task.sleep(for: .seconds(1.5))
                    copied = false
                }
            case .sendPrompt, .navigate:
                guard !busy else { return }
                busy = true
                Task {
                    await model.runSurfaceAction(card, action: action)
                    busy = false
                }
            }
        } label: {
            HStack(spacing: 5) {
                if busy {
                    ProgressView().controlSize(.mini)
                } else {
                    Image(systemName: copied ? "checkmark" : symbol)
                        .font(.system(size: compact ? 11 : 12, weight: .semibold))
                }
                Text(copied ? String(localized: "Copied") : action.label)
                    .lineLimit(1)
            }
            .font((compact ? Font.footnote : Font.subheadline).weight(.medium))
            .foregroundStyle(action.primary ? Color.white : BeutlTheme.textPrimary)
            .padding(.horizontal, compact ? 10 : 14)
            .frame(minHeight: compact ? 30 : 38)
            .background(action.primary ? BeutlTheme.accent : Color.white.opacity(0.08), in: .capsule)
            .overlay {
                if !action.primary {
                    Capsule().strokeBorder(AgentPalette.border)
                }
            }
        }
        .buttonStyle(.plain)
        .disabled(busy || copied)
        .accessibilityLabel(copied ? String(localized: "Copied") : action.label)
    }

    private var symbol: String {
        switch action {
        case .navigate: "arrow.up.right"
        case .sendPrompt: "paperplane.fill"
        case .copy: "doc.on.doc"
        }
    }
}

struct SurfacePillButtonStyle: ButtonStyle {
    let primary: Bool
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(primary ? Color.white : BeutlTheme.textPrimary)
            .padding(.horizontal, 16)
            .frame(minHeight: 38)
            .background(primary ? BeutlTheme.accent : Color.white.opacity(0.08), in: .capsule)
            .overlay {
                if !primary {
                    Capsule().strokeBorder(AgentPalette.border)
                }
            }
            .opacity(isEnabled ? (configuration.isPressed ? 0.8 : 1) : 0.45)
    }
}

/// What a card says about a picture or a live editor that stays on the desktop.
struct SurfaceImagePlaceholder: View {
    let path: String
    var height: CGFloat?

    var body: some View {
        VStack(spacing: 5) {
            Image(systemName: "photo")
                .font(.system(size: 20, weight: .medium))
                .foregroundStyle(AgentPalette.subtle)
            Text(fileName)
                .font(.caption2)
                .foregroundStyle(AgentPalette.muted)
                .lineLimit(1)
                .truncationMode(.middle)
            Text("On desktop")
                .font(.caption2)
                .foregroundStyle(AgentPalette.subtle)
        }
        .padding(.horizontal, 8)
        .frame(maxWidth: .infinity, minHeight: height ?? 80, maxHeight: height ?? .infinity)
        .background(Color.white.opacity(0.04), in: .rect(cornerRadius: 10, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(AgentPalette.border)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(String(localized: "Image on the desktop: \(fileName)"))
    }

    private var fileName: String {
        let name = URL(fileURLWithPath: path).lastPathComponent
        return name.isEmpty ? String(localized: "Image") : name
    }
}

private struct AgentSurfaceDesktopNote: View {
    let text: String

    var body: some View {
        Label(text, systemImage: "desktopcomputer")
            .font(.caption)
            .foregroundStyle(AgentPalette.subtle)
    }
}

// MARK: - Option gallery

private struct AgentSurfaceOptionGalleryView: View {
    let options: [AgentUiOption]
    let card: AgentSurfaceCard
    let model: AgentThreadModel
    let surface: AgentUiSurface
    @State private var applying: String?

    var body: some View {
        LazyVGrid(
            columns: [GridItem(.adaptive(minimum: 138), spacing: 12, alignment: .top)],
            alignment: .leading, spacing: 12)
        {
            ForEach(options, id: \.id) { option in
                tile(option)
            }
        }
    }

    private func tile(_ option: AgentUiOption) -> some View {
        let chosen = card.chosenOptionId(in: options) == option.id
        let busy = applying == option.id
        return VStack(alignment: .leading, spacing: 6) {
            ZStack(alignment: .topTrailing) {
                SurfaceImagePlaceholder(path: option.image, height: 96)
                    .overlay {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(chosen ? BeutlTheme.accent : Color.clear, lineWidth: 2)
                    }
                if chosen {
                    Label("Chosen", systemImage: "checkmark.circle.fill")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(BeutlTheme.accent, in: .capsule)
                        .padding(6)
                } else if let badge = option.badge, !badge.isEmpty {
                    Text(badge)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(BeutlTheme.textPrimary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(Color.black.opacity(0.55), in: .capsule)
                        .padding(6)
                }
            }
            Text(option.title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(BeutlTheme.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
            if let detail = option.detail, !detail.isEmpty {
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(AgentPalette.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Button {
                guard applying == nil else { return }
                applying = option.id
                Task {
                    if case .copy(_, let text, _)? = option.action {
                        UIPasteboard.general.string = text
                    }
                    await model.applySurfaceOption(card, option: option, surfaceTitle: surface.title)
                    applying = nil
                }
            } label: {
                HStack(spacing: 5) {
                    if busy {
                        ProgressView().controlSize(.mini)
                    } else {
                        Image(systemName: chosen ? "checkmark" : "paperplane.fill")
                            .font(.system(size: 11, weight: .semibold))
                    }
                    Text(chosen ? String(localized: "Applied") : String(localized: "Apply"))
                        .lineLimit(1)
                }
                .font(.footnote.weight(.medium))
                .foregroundStyle(chosen ? AgentPalette.muted : BeutlTheme.textPrimary)
                .padding(.horizontal, 10)
                .frame(minHeight: 30)
                .background(Color.white.opacity(0.08), in: .capsule)
                .overlay { Capsule().strokeBorder(AgentPalette.border) }
            }
            .buttonStyle(.plain)
            .disabled(applying != nil || chosen || model.isResponding(to: card))
            .accessibilityLabel(String(localized: "Apply \(option.title)"))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - Compare

private struct AgentSurfaceCompareView: View {
    let before: AgentUiCompareImage
    let after: AgentUiCompareImage
    @State private var sideBySide: Bool

    init(before: AgentUiCompareImage, after: AgentUiCompareImage, mode: AgentUiCompareMode) {
        self.before = before
        self.after = after
        _sideBySide = State(initialValue: mode == .sideBySide)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                sideBySide.toggle()
            } label: {
                Label(
                    sideBySide ? String(localized: "Split") : String(localized: "Side by side"),
                    systemImage: sideBySide ? "rectangle.split.2x1" : "rectangle.split.1x2")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(BeutlTheme.textPrimary)
                    .padding(.horizontal, 10)
                    .frame(minHeight: 30)
                    .background(Color.white.opacity(0.08), in: .capsule)
            }
            .buttonStyle(.plain)
            if sideBySide {
                HStack(alignment: .top, spacing: 10) {
                    side(before, fallback: String(localized: "Before"))
                    side(after, fallback: String(localized: "After"))
                }
            } else {
                HStack(spacing: 0) {
                    SurfaceImagePlaceholder(path: before.image, height: 150)
                    SurfaceImagePlaceholder(path: after.image, height: 150)
                }
                .overlay {
                    Rectangle().fill(Color.white.opacity(0.35)).frame(width: 1.5)
                }
                .overlay(alignment: .topLeading) {
                    sideBySideLabel(before.label ?? String(localized: "Before")).padding(8)
                }
                .overlay(alignment: .topTrailing) {
                    sideBySideLabel(after.label ?? String(localized: "After")).padding(8)
                }
            }
            AgentSurfaceDesktopNote(text: String(localized: "Images are on the desktop."))
        }
    }

    private func side(_ image: AgentUiCompareImage, fallback: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            SurfaceImagePlaceholder(path: image.image, height: 120)
            Text(image.label ?? fallback)
                .font(.caption)
                .foregroundStyle(AgentPalette.muted)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func sideBySideLabel(_ text: String) -> some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(BeutlTheme.textPrimary)
            .lineLimit(1)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Color.black.opacity(0.55), in: .capsule)
    }
}

// MARK: - Easing

private struct AgentSurfaceEasingView: View {
    let preset: String?
    let spline: [Double]?
    let target: AgentUiEasingTarget?
    let label: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(label ?? target?.propertyName ?? curveDescription)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(BeutlTheme.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
            AgentEasingCurveView(preset: preset, spline: spline)
                .frame(height: 120)
            Text(curveDescription)
                .font(.caption)
                .foregroundStyle(AgentPalette.muted)
            if target != nil {
                AgentSurfaceDesktopNote(text: String(localized: "Live editing is available on the desktop."))
            }
        }
    }

    private var curveDescription: String {
        if let spline, spline.count == 4 {
            return String(
                format: "Spline (%.2f, %.2f, %.2f, %.2f)",
                spline[0], spline[1], spline[2], spline[3])
        }
        return preset ?? String(localized: "Linear")
    }
}

private struct AgentEasingCurveView: View {
    let preset: String?
    let spline: [Double]?

    var body: some View {
        Canvas { context, size in
            let rect = CGRect(origin: .zero, size: size).insetBy(dx: 14, dy: 12)
            guard rect.width > 0, rect.height > 0 else { return }
            var grid = Path()
            for index in 1..<4 {
                let ratio = CGFloat(index) / 4
                let x = rect.minX + rect.width * ratio
                grid.move(to: CGPoint(x: x, y: rect.minY))
                grid.addLine(to: CGPoint(x: x, y: rect.maxY))
                let y = rect.minY + rect.height * ratio
                grid.move(to: CGPoint(x: rect.minX, y: y))
                grid.addLine(to: CGPoint(x: rect.maxX, y: y))
            }
            context.stroke(grid, with: .color(Color.white.opacity(0.06)), lineWidth: 1)

            var path = Path()
            if preset == "HoldEasing" {
                path.move(to: CGPoint(x: rect.minX, y: rect.maxY))
                path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
                path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
            } else if let points = controlPoints {
                path.move(to: CGPoint(x: rect.minX, y: rect.maxY))
                path.addCurve(
                    to: CGPoint(x: rect.maxX, y: rect.minY),
                    control1: CGPoint(
                        x: rect.minX + rect.width * CGFloat(points.0),
                        y: rect.maxY - rect.height * CGFloat(points.1)),
                    control2: CGPoint(
                        x: rect.minX + rect.width * CGFloat(points.2),
                        y: rect.maxY - rect.height * CGFloat(points.3)))
            } else {
                path.move(to: CGPoint(x: rect.minX, y: rect.maxY))
                path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
            }
            context.stroke(
                path, with: .color(BeutlTheme.accent),
                style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
        }
        .background(Color.white.opacity(0.03), in: .rect(cornerRadius: 10, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(AgentPalette.border)
        }
        .clipped()
        .accessibilityHidden(true)
    }

    private var controlPoints: (Double, Double, Double, Double)? {
        if let spline, spline.count == 4 {
            return (spline[0], spline[1], spline[2], spline[3])
        }
        guard let preset else { return nil }
        if preset.hasSuffix("EaseInOut") {
            return (0.45, 0.0, 0.55, 1.0)
        }
        if preset.hasSuffix("EaseIn") {
            return (0.55, 0.0, 1.0, 1.0)
        }
        if preset.hasSuffix("EaseOut") {
            return (0.0, 0.0, 0.45, 1.0)
        }
        switch preset {
        case "LinearEasing": return (0.0, 0.0, 1.0, 1.0)
        case "SpringEasing": return (0.2, 0.9, 0.3, 1.0)
        default: return nil
        }
    }
}

// MARK: - Property editor and embedded tool

private struct AgentSurfacePropertyEditorView: View {
    let targets: [AgentUiPropertyTarget]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(targets.enumerated()), id: \.offset) { _, target in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: "slider.horizontal.3")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(AgentPalette.subtle)
                        .frame(width: 20)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(target.label ?? target.propertyName)
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(BeutlTheme.textPrimary)
                        Text("\(target.propertyName) · \(shortId(target.objectId))")
                            .font(.caption)
                            .foregroundStyle(AgentPalette.muted)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
            }
            AgentSurfaceDesktopNote(text: String(localized: "Live editing is available on the desktop."))
        }
    }

    private func shortId(_ id: String) -> String {
        String(id.prefix(8))
    }
}

private struct AgentSurfaceToolView: View {
    let toolId: String
    let label: String?

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 20, weight: .medium))
                .foregroundStyle(AgentPalette.muted)
                .frame(width: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(label ?? name)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(BeutlTheme.textPrimary)
                Text("This tool runs on the desktop.")
                    .font(.caption)
                    .foregroundStyle(AgentPalette.muted)
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.white.opacity(0.04), in: .rect(cornerRadius: 12, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(AgentPalette.border)
        }
    }

    private var name: String {
        switch toolId {
        case "color_scopes": String(localized: "Color Scopes")
        case "audio_visualizer": String(localized: "Audio Visualizer")
        case "color_grading": String(localized: "Color Grading")
        default: toolId
        }
    }

    private var symbol: String {
        switch toolId {
        case "color_scopes": "circle.lefthalf.filled"
        case "audio_visualizer": "waveform"
        case "color_grading": "slider.horizontal.3"
        default: "wrench.and.screwdriver"
        }
    }
}

// MARK: - Form

private enum SurfaceFormDraft: Equatable {
    case choice(Set<String>)
    case number(Double)
    case color(UInt32?)
    case palette([UInt32])
    case duration(String)
    case font(String?)
    case toggle(Bool)
    case text(String)
}

private struct AgentSurfaceFormView: View {
    let form: AgentUiFormNode
    let card: AgentSurfaceCard
    let model: AgentThreadModel
    let surfaceTitle: String
    let frameRate: PreviewFrameRate
    @State private var drafts: [String: SurfaceFormDraft]
    @State private var errors: [String: String] = [:]
    @State private var busyAction: String?

    init(form: AgentUiFormNode, card: AgentSurfaceCard, model: AgentThreadModel, surfaceTitle: String,
         frameRate: PreviewFrameRate) {
        self.form = form
        self.card = card
        self.model = model
        self.surfaceTitle = surfaceTitle
        self.frameRate = frameRate
        _drafts = State(initialValue: Self.initialDrafts(form, frameRate: frameRate))
    }

    var body: some View {
        if let result = card.formResult {
            summary(result)
        } else {
            formBody
        }
    }

    private var formBody: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(form.fields, id: \.id) { field in
                fieldView(field)
            }
            AgentSurfaceFlowLayout(spacing: 8) {
                Button {
                    submit()
                } label: {
                    if busyAction == "submit" {
                        ProgressView().controlSize(.small)
                    } else {
                        Text(form.submitLabel ?? String(localized: "Submit"))
                    }
                }
                .buttonStyle(SurfacePillButtonStyle(primary: true))
                .disabled(busyAction != nil || model.isResponding(to: card))

                Button {
                    skip()
                } label: {
                    if busyAction == "skip" {
                        ProgressView().controlSize(.small)
                    } else {
                        Text(form.skipLabel ?? String(localized: "Skip"))
                    }
                }
                .buttonStyle(SurfacePillButtonStyle(primary: false))
                .disabled(busyAction != nil || model.isResponding(to: card))
            }
        }
    }

    @ViewBuilder
    private func fieldView(_ field: AgentUiFormField) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if case .toggle = field.kind {
                HStack(alignment: .center, spacing: 10) {
                    fieldLabel(field)
                    Spacer(minLength: 0)
                    Toggle("", isOn: toggleBinding(field.id))
                        .labelsHidden()
                        .tint(BeutlTheme.accent)
                        .accessibilityLabel(field.label)
                }
            } else {
                fieldLabel(field)
                control(for: field)
            }
            if let help = field.help, !help.isEmpty {
                Text(help)
                    .font(.caption)
                    .foregroundStyle(AgentPalette.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let error = errors[field.id] {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(BeutlTheme.missing)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func fieldLabel(_ field: AgentUiFormField) -> some View {
        Text(field.required ? "\(field.label) *" : field.label)
            .font(.footnote.weight(.semibold))
            .foregroundStyle(BeutlTheme.textPrimary)
            .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder
    private func control(for field: AgentUiFormField) -> some View {
        switch field.kind {
        case .choice(let options, let multiple, _):
            let selected = selectedChoices(field.id)
            AgentSurfaceFlowLayout(spacing: 6) {
                ForEach(options, id: \.id) { option in
                    let isOn = selected.contains(option.id)
                    Button {
                        toggleChoice(field.id, option.id, multiple: multiple)
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            if let image = option.image {
                                SurfaceImagePlaceholder(path: image, height: 64)
                                    .frame(width: 120)
                            }
                            HStack(alignment: .center, spacing: 6) {
                                choiceVisual(option)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(option.label)
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(BeutlTheme.textPrimary)
                                    if let detail = option.detail, !detail.isEmpty {
                                        Text(detail)
                                            .font(.caption2)
                                            .foregroundStyle(AgentPalette.muted)
                                    }
                                }
                            }
                        }
                        .padding(.horizontal, 9)
                        .padding(.vertical, 6)
                        .background(
                            isOn ? BeutlTheme.accent.opacity(0.18) : Color.white.opacity(0.05),
                            in: .rect(cornerRadius: 10, style: .continuous))
                        .overlay {
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .strokeBorder(isOn ? BeutlTheme.accent : AgentPalette.border)
                        }
                        .contentShape(.rect(cornerRadius: 10, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(isOn ? .isSelected : [])
                }
            }
        case .number(let min, let max, let step, let unit, _):
            let value = numberValue(field.id)
            if max > min {
                HStack(spacing: 10) {
                    if let step, step > 0 {
                        Slider(value: numberBinding(field.id, min: min, max: max, step: step), in: min...max, step: step)
                            .tint(BeutlTheme.accent)
                    } else {
                        Slider(value: numberBinding(field.id, min: min, max: max, step: nil), in: min...max)
                            .tint(BeutlTheme.accent)
                    }
                    Text(AgentUiFormAnswers.numberText(value, min: min, step: step, unit: unit))
                        .font(.caption.monospacedDigit().weight(.medium))
                        .foregroundStyle(BeutlTheme.textPrimary)
                        .padding(.horizontal, 8)
                        .frame(minWidth: 60, minHeight: 30)
                        .background(Color.white.opacity(0.06), in: .rect(cornerRadius: 8, style: .continuous))
                }
            } else {
                Text(AgentUiFormAnswers.numberText(value, min: min, step: step, unit: unit))
                    .font(.caption.monospacedDigit().weight(.medium))
                    .foregroundStyle(BeutlTheme.textPrimary)
                    .padding(.horizontal, 8)
                    .frame(minHeight: 30)
                    .background(Color.white.opacity(0.06), in: .rect(cornerRadius: 8, style: .continuous))
            }
        case .color:
            HStack(spacing: 10) {
                ColorPicker("", selection: colorBinding(field.id), supportsOpacity: true)
                    .labelsHidden()
                if let argb = colorValue(field.id) {
                    Text(AgentUiFormAnswers.formatColor(argb))
                        .font(.caption.monospaced())
                        .foregroundStyle(AgentPalette.muted)
                    Button {
                        drafts[field.id] = .color(nil)
                        errors[field.id] = nil
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 15))
                            .foregroundStyle(AgentPalette.muted)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Clear color")
                } else {
                    Text("Pick a color")
                        .font(.caption)
                        .foregroundStyle(AgentPalette.subtle)
                }
            }
        case .palette(_, let maxColors):
            let colors = paletteValue(field.id)
            AgentSurfaceFlowLayout(spacing: 8) {
                ForEach(Array(colors.enumerated()), id: \.offset) { index, _ in
                    HStack(spacing: 4) {
                        ColorPicker(
                            "", selection: paletteColorBinding(field.id, index: index), supportsOpacity: true)
                            .labelsHidden()
                        Button {
                            removePaletteColor(field.id, index: index)
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 14))
                                .foregroundStyle(AgentPalette.muted)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Remove color")
                    }
                }
                if colors.count < maxColors {
                    Button {
                        addPaletteColor(field.id, maxColors: maxColors)
                    } label: {
                        Label("Add color", systemImage: "plus")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(BeutlTheme.textPrimary)
                            .padding(.horizontal, 10)
                            .frame(minHeight: 32)
                            .background(Color.white.opacity(0.06), in: .capsule)
                    }
                    .buttonStyle(.plain)
                }
            }
        case .duration(_, let min, let max):
            TextField("00:00:02.50 · 75f · 2.5s", text: durationBinding(field.id))
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .font(.subheadline.monospaced())
                .padding(.horizontal, 12)
                .frame(minHeight: 40)
                .background(Color.white.opacity(0.05), in: .rect(cornerRadius: 10, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(errors[field.id] != nil ? BeutlTheme.missing : AgentPalette.border)
                }
        case .font(let options, _):
            let selected = fontValue(field.id)
            Menu {
                ForEach(options, id: \.self) { option in
                    Button(option) {
                        drafts[field.id] = .font(option)
                        errors[field.id] = nil
                    }
                }
            } label: {
                HStack {
                    Text(selected ?? String(localized: "Choose a font"))
                        .font(selected.flatMap { UIFont(name: $0, size: 15) } != nil
                            ? .custom(selected ?? "", size: 15) : .subheadline)
                        .foregroundStyle(selected == nil ? AgentPalette.subtle : BeutlTheme.textPrimary)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.caption)
                        .foregroundStyle(AgentPalette.muted)
                }
                .padding(.horizontal, 12)
                .frame(minHeight: 40)
                .background(Color.white.opacity(0.05), in: .rect(cornerRadius: 10, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(AgentPalette.border)
                }
            }
        case .toggle:
            EmptyView()
        case .text(_, let placeholder, let maxLength):
            TextField(placeholder ?? "", text: textBinding(field.id, maxLength: maxLength), axis: .vertical)
                .lineLimit(1...4)
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .frame(minHeight: 40)
                .background(Color.white.opacity(0.05), in: .rect(cornerRadius: 10, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(AgentPalette.border)
                }
        }
    }

    @ViewBuilder
    private func choiceVisual(_ option: AgentUiChoiceOption) -> some View {
        if let argb = AgentUiFormAnswers.parseColor(option.color) {
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .fill(Color(argb: argb))
                .frame(width: 18, height: 18)
                .overlay {
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.25))
                }
        } else if let aspect = option.aspect, let ratio = Self.aspectRatio(aspect) {
            RoundedRectangle(cornerRadius: 2, style: .continuous)
                .strokeBorder(AgentPalette.muted, lineWidth: 1.5)
                .aspectRatio(ratio, contentMode: .fit)
                .frame(width: 22, height: 18)
                .accessibilityLabel(aspect)
        }
    }

    // MARK: Form summary

    private func summary(_ result: AgentUiFormResult) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: result.isSkipped ? "arrow.right.circle.fill" : "checkmark.circle.fill")
                    .foregroundStyle(result.isSkipped ? AgentPalette.muted : BeutlTheme.online)
                Text(result.isSkipped ? String(localized: "Skipped") : String(localized: "Submitted"))
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(BeutlTheme.textPrimary)
            }
            if !result.isSkipped, let values = result.values {
                ForEach(form.fields, id: \.id) { field in
                    let answer = AgentUiFormAnswers.format(field: field, values: values, frameRate: frameRate)
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(field.label)
                            .font(.caption)
                            .foregroundStyle(AgentPalette.muted)
                            .frame(minWidth: 66, maxWidth: 120, alignment: .leading)
                        VStack(alignment: .leading, spacing: 3) {
                            let colors = summaryColors(field: field, values: values)
                            if !colors.isEmpty {
                                HStack(spacing: 4) {
                                    ForEach(colors, id: \.self) { argb in
                                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                                            .fill(Color(argb: argb))
                                            .frame(width: 14, height: 14)
                                            .overlay {
                                                RoundedRectangle(cornerRadius: 4, style: .continuous)
                                                    .strokeBorder(Color.white.opacity(0.2))
                                            }
                                    }
                                }
                            }
                            Text(answer ?? String(localized: "No answer"))
                                .font(.caption)
                                .foregroundStyle(answer == nil ? AgentPalette.subtle : BeutlTheme.textPrimary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 0)
                    }
                }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.white.opacity(0.04), in: .rect(cornerRadius: 10, style: .continuous))
    }

    private func summaryColors(field: AgentUiFormField, values: JSONValue) -> [UInt32] {
        guard let object = values.jsonObject, let value = object[field.id] else { return [] }
        let items: [JSONValue]
        switch value {
        case .array(let array): items = array
        case .string: items = [value]
        default: items = []
        }
        var result: [UInt32] = []
        for item in items {
            guard case .string(let text) = item else { continue }
            let colorText: String?
            if case .choice(let options, _, _) = field.kind {
                colorText = options.first { $0.id == text }?.color
            } else if case .color = field.kind {
                colorText = text
            } else if case .palette = field.kind {
                colorText = text
            } else {
                colorText = nil
            }
            if let argb = AgentUiFormAnswers.parseColor(colorText) {
                result.append(argb)
            }
        }
        return result
    }

    // MARK: Values and validation

    private static func initialDrafts(_ form: AgentUiFormNode, frameRate: PreviewFrameRate) -> [String: SurfaceFormDraft] {
        var result: [String: SurfaceFormDraft] = [:]
        for field in form.fields {
            switch field.kind {
            case .choice(let options, _, let defaults):
                let valid = Set(options.map(\.id))
                result[field.id] = .choice(Set(defaults).intersection(valid))
            case .number(let min, let max, let step, _, let defaultValue):
                result[field.id] = .number(snap(defaultValue ?? min, min: min, max: max, step: step))
            case .color(let defaultValue):
                result[field.id] = .color(AgentUiFormAnswers.parseColor(defaultValue))
            case .palette(let defaults, let maxColors):
                let colors = defaults.compactMap(AgentUiFormAnswers.parseColor)
                result[field.id] = .palette(Array(colors.prefix(max(0, maxColors))))
            case .duration(let defaultValue, _, _):
                let text = defaultValue.map {
                    PreviewTimecode.format($0, rate: frameRate, showsHours: true)
                } ?? ""
                result[field.id] = .duration(text)
            case .font(let options, let defaultValue):
                result[field.id] = .font(defaultValue.flatMap { options.contains($0) ? $0 : nil })
            case .toggle(let defaultValue):
                result[field.id] = .toggle(defaultValue)
            case .text(let defaultValue, _, _):
                result[field.id] = .text(defaultValue ?? "")
            }
        }
        return result
    }

    private static func snap(_ value: Double, min: Double, max: Double, step: Double?) -> Double {
        guard value.isFinite, min.isFinite, max.isFinite, min <= max else { return min.isFinite ? min : 0 }
        var snapped = Swift.min(Swift.max(value, min), max)
        if let step, step.isFinite, step > 0 {
            let quotient = (snapped - min) / step
            if quotient.isFinite {
                snapped = min + quotient.rounded() * step
            }
            snapped = Swift.min(Swift.max(snapped, min), max)
        }
        return snapped
    }

    private static func aspectRatio(_ text: String) -> Double? {
        let parts = text.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2, let width = Double(parts[0]), let height = Double(parts[1]),
              width > 0, height > 0
        else { return nil }
        let ratio = width / height
        return ratio.isFinite && ratio > 0 ? ratio : nil
    }

    private func selectedChoices(_ id: String) -> Set<String> {
        if case .choice(let set) = drafts[id] { return set }
        return []
    }

    private func toggleChoice(_ fieldId: String, _ optionId: String, multiple: Bool) {
        var selected = selectedChoices(fieldId)
        if multiple {
            if selected.contains(optionId) { selected.remove(optionId) } else { selected.insert(optionId) }
        } else if selected.contains(optionId) {
            selected.removeAll()
        } else {
            selected = [optionId]
        }
        drafts[fieldId] = .choice(selected)
        errors[fieldId] = nil
    }

    private func numberValue(_ id: String) -> Double {
        if case .number(let value) = drafts[id] { return value }
        return 0
    }

    private func numberBinding(_ fieldId: String, min: Double, max: Double, step: Double?) -> Binding<Double> {
        Binding(get: { numberValue(fieldId) }, set: { newValue in
            drafts[fieldId] = .number(Self.snap(newValue, min: min, max: max, step: step))
            errors[fieldId] = nil
        })
    }

    private func colorValue(_ id: String) -> UInt32? {
        if case .color(let value) = drafts[id] { return value }
        return nil
    }

    private func colorBinding(_ fieldId: String) -> Binding<Color> {
        Binding(
            get: { Color(argb: colorValue(fieldId) ?? 0xFFFF_FFFF) },
            set: { newValue in
                drafts[fieldId] = .color(Self.argb(newValue))
                errors[fieldId] = nil
            })
    }

    private func paletteValue(_ id: String) -> [UInt32] {
        if case .palette(let colors) = drafts[id] { return colors }
        return []
    }

    private func paletteColorBinding(_ fieldId: String, index: Int) -> Binding<Color> {
        Binding(
            get: {
                let colors = paletteValue(fieldId)
                return Color(argb: colors.indices.contains(index) ? colors[index] : 0xFFFF_FFFF)
            },
            set: { newValue in
                var colors = paletteValue(fieldId)
                guard colors.indices.contains(index) else { return }
                colors[index] = Self.argb(newValue)
                drafts[fieldId] = .palette(colors)
                errors[fieldId] = nil
            })
    }

    private func addPaletteColor(_ fieldId: String, maxColors: Int) {
        var colors = paletteValue(fieldId)
        guard colors.count < maxColors else { return }
        colors.append(colors.last ?? 0xFFFF_FFFF)
        drafts[fieldId] = .palette(colors)
        errors[fieldId] = nil
    }

    private func removePaletteColor(_ fieldId: String, index: Int) {
        var colors = paletteValue(fieldId)
        guard colors.indices.contains(index) else { return }
        colors.remove(at: index)
        drafts[fieldId] = .palette(colors)
        errors[fieldId] = nil
    }

    private func durationBinding(_ fieldId: String) -> Binding<String> {
        Binding(
            get: {
                if case .duration(let text) = drafts[fieldId] { return text }
                return ""
            },
            set: { newValue in
                drafts[fieldId] = .duration(newValue)
                errors[fieldId] = nil
            })
    }

    private func fontValue(_ fieldId: String) -> String? {
        if case .font(let value) = drafts[fieldId] { return value }
        return nil
    }

    private func toggleBinding(_ fieldId: String) -> Binding<Bool> {
        Binding(
            get: {
                if case .toggle(let value) = drafts[fieldId] { return value }
                return false
            },
            set: { newValue in
                drafts[fieldId] = .toggle(newValue)
                errors[fieldId] = nil
            })
    }

    private func textBinding(_ fieldId: String, maxLength: Int) -> Binding<String> {
        Binding(
            get: {
                if case .text(let text) = drafts[fieldId] { return text }
                return ""
            },
            set: { newValue in
                drafts[fieldId] = .text(String(newValue.prefix(maxLength)))
                errors[fieldId] = nil
            })
    }

    private static func argb(_ color: Color) -> UInt32 {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        if UIColor(color).getRed(&r, green: &g, blue: &b, alpha: &a) {
            func channel(_ value: CGFloat) -> UInt32 {
                UInt32((min(max(value, 0), 1) * 255).rounded())
            }
            return (channel(a) << 24) | (channel(r) << 16) | (channel(g) << 8) | channel(b)
        }
        return 0xFFFF_FFFF
    }

    private func value(for field: AgentUiFormField) -> (value: JSONValue?, error: String?) {
        switch field.kind {
        case .choice(let options, let multiple, _):
            let selected = selectedChoices(field.id)
            let ids = options.map(\.id).filter { selected.contains($0) }
            if ids.isEmpty { return (nil, nil) }
            if multiple {
                return (.array(ids.map { .string($0) }), nil)
            }
            return (.string(ids[0]), nil)
        case .number(let min, let max, let step, _, _):
            guard case .number(let raw) = drafts[field.id] else { return (nil, nil) }
            return (.number(Self.snap(raw, min: min, max: max, step: step)), nil)
        case .color:
            guard let argb = colorValue(field.id) else { return (nil, nil) }
            return (.string(AgentUiFormAnswers.formatColor(argb)), nil)
        case .palette:
            let colors = paletteValue(field.id)
            if colors.isEmpty { return (nil, nil) }
            return (.array(colors.map { .string(AgentUiFormAnswers.formatColor($0)) }), nil)
        case .duration(let defaultValue, let min, let max):
            guard case .duration(let raw) = drafts[field.id] else { return (nil, nil) }
            let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if text.isEmpty { return (nil, nil) }
            if let defaultValue,
               text == PreviewTimecode.format(defaultValue, rate: frameRate, showsHours: true)
            {
                return (.number(defaultValue), nil)
            }
            guard let seconds = AgentUiFormAnswers.parseDuration(text, frameRate: frameRate) else {
                return (nil, String(localized: "Enter a time such as 00:00:02.50, 00:00:02:15, 75f or 2.5s."))
            }
            let lower = min ?? 0
            let upper = max ?? 86400
            guard seconds >= lower, seconds <= upper else {
                let from = PreviewTimecode.format(lower, rate: frameRate, showsHours: true)
                let to = PreviewTimecode.format(upper, rate: frameRate, showsHours: true)
                return (nil, String(localized: "Enter a time from \(from) to \(to)."))
            }
            return (.number(seconds), nil)
        case .font:
            guard let name = fontValue(field.id) else { return (nil, nil) }
            return (.string(name), nil)
        case .toggle:
            guard case .toggle(let value) = drafts[field.id] else { return (.bool(false), nil) }
            return (.bool(value), nil)
        case .text:
            guard case .text(let raw) = drafts[field.id] else { return (nil, nil) }
            let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty ? (nil, nil) : (.string(text), nil)
        }
    }

    private func submit() {
        guard busyAction == nil, card.formResult == nil, !model.isResponding(to: card) else { return }
        var newErrors: [String: String] = [:]
        var values: [String: JSONValue] = [:]
        for field in form.fields {
            let checked = value(for: field)
            if let error = checked.error {
                newErrors[field.id] = error
            }
            if let value = checked.value {
                values[field.id] = value
            } else {
                values[field.id] = .null
                if field.required, newErrors[field.id] == nil {
                    newErrors[field.id] = String(localized: "Answer this to submit the form.")
                }
            }
        }
        errors = newErrors
        guard newErrors.isEmpty else { return }
        let prompt = AgentUiFormAnswers.submitPrompt(
            title: surfaceTitle, form: form, values: values, frameRate: frameRate)
        busyAction = "submit"
        Task {
            await model.submitSurfaceForm(card, values: values, prompt: prompt)
            busyAction = nil
        }
    }

    private func skip() {
        guard busyAction == nil, card.formResult == nil, !model.isResponding(to: card) else { return }
        errors = [:]
        let prompt = AgentUiFormAnswers.skipPrompt(title: surfaceTitle)
        busyAction = "skip"
        Task {
            await model.skipSurfaceForm(card, prompt: prompt)
            busyAction = nil
        }
    }
}

// MARK: - Layout and colors

/// Wraps children into rows, as the desktop's horizontal stacks and chip rows do.
struct AgentSurfaceFlowLayout: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        var widest: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(
                ProposedViewSize(width: maxWidth.isFinite ? maxWidth : nil, height: nil))
            if x > 0, x + size.width > maxWidth {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
            widest = max(widest, x - spacing)
        }
        return CGSize(
            width: maxWidth.isFinite ? min(widest, maxWidth) : widest,
            height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let maxWidth = bounds.width
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(ProposedViewSize(width: maxWidth, height: nil))
            if x > 0, x + size.width > maxWidth {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            subview.place(
                at: CGPoint(x: bounds.minX + x, y: bounds.minY + y), anchor: .topLeading,
                proposal: ProposedViewSize(size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}

extension Color {
    init(argb: UInt32) {
        let alpha = Double((argb >> 24) & 0xFF) / 255
        let red = Double((argb >> 16) & 0xFF) / 255
        let green = Double((argb >> 8) & 0xFF) / 255
        let blue = Double(argb & 0xFF) / 255
        self.init(.sRGB, red: red, green: green, blue: blue, opacity: alpha)
    }
}
