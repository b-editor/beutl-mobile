import SwiftUI

// The app's shared building blocks. Screens compose these instead of styling raw shapes, so that a card, a button or
// a status reads the same everywhere. See `docs/design-spec.md` §2.4.

// MARK: - Surfaces

extension View {
    /// A card: a filled rounded rectangle with a hairline.
    func beutlCard(
        radius: CGFloat = BeutlTheme.Radius.large, fill: some ShapeStyle = BeutlTheme.surface,
        stroke: Color = BeutlTheme.border
    ) -> some View {
        background(fill, in: .rect(cornerRadius: radius, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(stroke)
            }
    }
}

// MARK: - Buttons

/// The app's text buttons: a capsule filled by its role.
struct BeutlButtonStyle: ButtonStyle {
    enum Role {
        /// The action a card or screen is about: Beutl blue.
        case primary
        /// An alternative next to the primary one.
        case secondary
        /// Declines or removes.
        case destructive
    }

    enum Size {
        /// 44 pt tall: actions that end a card.
        case regular
        /// 44 pt tall with a smaller label: alternatives that share a row.
        case medium
        /// 34 pt tall: actions inside a card's content.
        case compact
    }

    var role: Role = .primary
    var size: Size = .regular
    /// Stretches to the width offered.
    var fills = false
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(size == .regular ? .body.weight(.semibold) : .subheadline.weight(.semibold))
            .lineLimit(1)
            .foregroundStyle(foreground)
            .padding(.horizontal, size == .regular ? 20 : 14)
            .frame(maxWidth: fills ? .infinity : nil, minHeight: size == .compact ? 34 : 44)
            .background(background, in: .capsule)
            .overlay {
                if role == .secondary {
                    Capsule().strokeBorder(BeutlTheme.border)
                }
            }
            .contentShape(.capsule)
            .opacity(isEnabled ? 1 : 0.4)
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .brightness(configuration.isPressed ? -0.06 : 0)
            .animation(.snappy(duration: 0.18), value: configuration.isPressed)
    }

    private var foreground: Color {
        switch role {
        case .primary: .white
        case .secondary: BeutlTheme.textPrimary
        case .destructive: BeutlTheme.danger
        }
    }

    private var background: Color {
        switch role {
        case .primary: BeutlTheme.accent
        case .secondary: BeutlTheme.surfaceHigh
        case .destructive: BeutlTheme.danger.opacity(0.14)
        }
    }
}

extension ButtonStyle where Self == BeutlButtonStyle {
    static func beutl(_ role: BeutlButtonStyle.Role = .primary, size: BeutlButtonStyle.Size = .regular,
                      fills: Bool = false) -> BeutlButtonStyle {
        BeutlButtonStyle(role: role, size: size, fills: fills)
    }
}

/// A card that sinks a little under the finger.
struct CardButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.975 : 1)
            .opacity(configuration.isPressed ? 0.85 : 1)
            .animation(.snappy(duration: 0.2), value: configuration.isPressed)
    }
}

/// A label whose title gives way to a spinner while its action runs, keeping the button's size.
struct BusyLabel: View {
    let title: String
    var systemImage: String?
    let isBusy: Bool

    var body: some View {
        ZStack {
            Group {
                if let systemImage {
                    Label(title, systemImage: systemImage)
                } else {
                    Text(title)
                }
            }
            .opacity(isBusy ? 0 : 1)
            if isBusy {
                ProgressView().controlSize(.small)
            }
        }
    }
}

/// Buttons side by side at one width, the widest one's. Its ideal width is what they need at that width, so a
/// `ViewThatFits` falls back to stacking them before any label would be cut short.
struct EqualWidthRow: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let ideals = subviews.map { $0.sizeThatFits(.unspecified) }
        let height = ideals.map(\.height).max() ?? 0
        let needed = (ideals.map(\.width).max() ?? 0) * CGFloat(subviews.count)
            + spacing * CGFloat(max(0, subviews.count - 1))
        guard let width = proposal.width, width.isFinite else { return CGSize(width: needed, height: height) }
        return CGSize(width: max(width, 0), height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard !subviews.isEmpty else { return }
        let count = CGFloat(subviews.count)
        let width = max(0, (bounds.width - spacing * (count - 1)) / count)
        for (index, subview) in subviews.enumerated() {
            subview.place(
                at: CGPoint(x: bounds.minX + CGFloat(index) * (width + spacing), y: bounds.minY),
                proposal: ProposedViewSize(width: width, height: bounds.height))
        }
    }
}

// MARK: - Text

/// The small uppercase line over a card's title.
struct Eyebrow: View {
    let text: String
    var symbol: String?
    var tint: Color = BeutlTheme.textSecondary

    var body: some View {
        HStack(spacing: 5) {
            if let symbol {
                Image(systemName: symbol)
                    .font(.system(size: 11, weight: .bold))
            }
            Text(text)
                .font(.caption.weight(.bold))
                .tracking(0.6)
                .textCase(.uppercase)
        }
        .foregroundStyle(tint)
        .accessibilityElement(children: .combine)
    }
}

/// A section's title, its count and an optional trailing control.
struct SectionHeader<Trailing: View>: View {
    let title: String
    var count: Int?
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(title)
                .font(.title3.weight(.bold))
                .foregroundStyle(BeutlTheme.textPrimary)
            if let count {
                Text(count, format: .number)
                    .font(.subheadline.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(BeutlTheme.textTertiary)
            }
            Spacer(minLength: 0)
            trailing
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

extension SectionHeader where Trailing == EmptyView {
    init(title: String, count: Int? = nil) {
        self.init(title: title, count: count) { EmptyView() }
    }
}

// MARK: - Status

/// What an agent is doing, as a pill over a project's picture: working, waiting for approval, or idle. On any frame it
/// stays legible: waiting is amber with a black label, the others white on a dark translucent fill.
struct AgentStatePill: View {
    let state: ProjectRow.Badge

    var body: some View {
        HStack(spacing: 5) {
            switch state {
            case .working:
                PulseDot(color: BeutlTheme.working, size: 6)
                Text("Working")
            case .needsApproval:
                Image(systemName: "hand.raised.fill")
                    .font(.system(size: 10, weight: .bold))
                Text("Needs approval")
            case .idle:
                Image(systemName: "moon.zzz.fill")
                    .font(.system(size: 10, weight: .bold))
                Text("Idle")
            }
        }
        .font(.caption.weight(.semibold))
        .lineLimit(1)
        .foregroundStyle(state == .needsApproval ? .black : .white)
        .padding(.horizontal, 9)
        .padding(.vertical, 4)
        .background(state == .needsApproval ? BeutlTheme.attention : Color.black.opacity(0.55), in: .capsule)
        .fixedSize()
        .accessibilityElement(children: .combine)
    }
}

/// A dot that breathes while something is live. Still with Reduce Motion.
struct PulseDot: View {
    var color: Color = BeutlTheme.working
    var size: CGFloat = 8
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isPulsing = false

    var body: some View {
        Circle()
            .fill(color)
            .frame(width: size, height: size)
            .background {
                if !reduceMotion {
                    Circle()
                        .fill(color.opacity(0.45))
                        .scaleEffect(isPulsing ? 2.4 : 1)
                        .opacity(isPulsing ? 0 : 1)
                }
            }
            .onAppear {
                guard !reduceMotion else { return }
                withAnimation(.easeOut(duration: 1.4).repeatForever(autoreverses: false)) { isPulsing = true }
            }
            .accessibilityHidden(true)
    }
}

/// A desktop's presence: green when online, grey otherwise.
struct StatusDot: View {
    var isOnline: Bool

    var body: some View {
        Circle()
            .fill(isOnline ? BeutlTheme.online : BeutlTheme.textTertiary)
            .frame(width: 8, height: 8)
            .overlay {
                if isOnline {
                    Circle().strokeBorder(BeutlTheme.online.opacity(0.35), lineWidth: 3).scaleEffect(1.9)
                }
            }
            .accessibilityLabel(isOnline ? "Online" : "Offline")
    }
}

/// A symbol in a tinted rounded square, as banners and empty states lead with.
struct IconTile: View {
    let symbol: String
    var tint: Color = BeutlTheme.accentBright
    var size: CGFloat = 36

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: size * 0.45, weight: .semibold))
            .symbolRenderingMode(.hierarchical)
            .foregroundStyle(tint)
            .frame(width: size, height: size)
            .background(tint.opacity(0.14), in: .rect(cornerRadius: size * 0.3, style: .continuous))
            .accessibilityHidden(true)
    }
}

/// A glass capsule that says something about the screen: an error, a queued message, the desktop being offline.
struct StatusCapsule: View {
    let text: String
    var symbol = "desktopcomputer"
    /// The symbol's colour; the text's own when nil.
    var tint: Color?
    /// Shown as "Try Again" after the text, when what failed can be started again.
    var retry: (() -> Void)?
    /// Shown as a close button after the text, for a message the user puts away.
    var dismiss: (() -> Void)?

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(tint ?? BeutlTheme.textSecondary)
                .accessibilityHidden(true)
            Text(text)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let retry {
                Button("Try Again", action: retry)
                    .buttonStyle(.beutl(.secondary, size: .compact))
            }
            if let dismiss {
                Button(action: dismiss) {
                    Image(systemName: "xmark")
                        .font(.system(size: 12, weight: .bold))
                        .frame(width: 30, height: 30)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Dismiss")
            }
        }
        .font(.footnote.weight(.medium))
        .foregroundStyle(BeutlTheme.textPrimary)
        .padding(.leading, 16)
        .padding(.trailing, dismiss == nil && retry == nil ? 16 : 7)
        .padding(.vertical, 6)
        .frame(minHeight: 44)
        .glassEffect(.regular, in: .rect(cornerRadius: 22, style: .continuous))
        .accessibilityElement(children: .combine)
    }
}

/// A full-screen state with nothing else to show: loading failed, nothing there yet, no results.
struct EmptyStateView<Actions: View>: View {
    let symbol: String
    let title: String
    var message: String?
    var tint: Color = BeutlTheme.textSecondary
    @ViewBuilder var actions: Actions

    var body: some View {
        VStack(spacing: 14) {
            IconTile(symbol: symbol, tint: tint, size: 56)
                .padding(.bottom, 4)
            Text(title)
                .font(.title3.weight(.bold))
                .foregroundStyle(BeutlTheme.textPrimary)
            if let message {
                Text(message)
                    .font(.subheadline)
                    .foregroundStyle(BeutlTheme.textSecondary)
            }
            actions
                .padding(.top, 6)
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: 340)
        .padding(.horizontal, 32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

extension EmptyStateView where Actions == EmptyView {
    init(symbol: String, title: String, message: String? = nil, tint: Color = BeutlTheme.textSecondary) {
        self.init(symbol: symbol, title: title, message: message, tint: tint) { EmptyView() }
    }
}

// MARK: - Motion

/// A highlight that sweeps across text while something runs. Off with Reduce Motion.
struct Shimmer: ViewModifier {
    let isActive: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        if isActive, !reduceMotion {
            content.overlay {
                TimelineView(.animation) { context in
                    GeometryReader { geometry in
                        let cycle = 2.4, sweep = 1.2
                        let phase = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: cycle)
                        let progress = min(phase / sweep, 1)
                        let band: CGFloat = 64
                        let x = -band + (geometry.size.width + band * 2) * progress
                        content
                            .foregroundStyle(BeutlTheme.textPrimary)
                            .mask(alignment: .leading) {
                                LinearGradient(
                                    colors: [.clear, .white.opacity(0.6), .white, .white.opacity(0.6), .clear],
                                    startPoint: .leading, endPoint: .trailing)
                                    .frame(width: band)
                                    .offset(x: x)
                            }
                    }
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
        } else {
            content
        }
    }
}

/// A thin bar whose light runs along it while an agent works, as an indeterminate progress line.
struct WorkingBar: View {
    var color: Color = BeutlTheme.working
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Rectangle().fill(color.opacity(0.22))
                if !reduceMotion {
                    TimelineView(.animation) { context in
                        let cycle = 1.6
                        let phase = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: cycle)
                            / cycle
                        let band = geometry.size.width * 0.4
                        LinearGradient(
                            colors: [color.opacity(0), color, color.opacity(0)], startPoint: .leading,
                            endPoint: .trailing)
                            .frame(width: band)
                            .offset(x: -band + (geometry.size.width + band) * phase)
                    }
                }
            }
        }
        .frame(height: 2)
        .clipped()
        .accessibilityHidden(true)
    }
}
