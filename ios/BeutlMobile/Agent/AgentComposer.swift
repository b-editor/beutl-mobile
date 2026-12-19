import SwiftUI

// MARK: Forms

/// The composer's two forms: a capsule while the text fits one line of the capsule's field, and a card with the text on
/// top and a toolbar row under it once the text has more than one line, typed or wrapped.
enum AgentComposerForm: Equatable, Sendable {
    case capsule
    case card

    /// The form for `text`, whose height measured at the capsule field's width is `textHeight` with lines
    /// `lineHeight` tall. Measuring at the capsule's width, whatever the form shown, keeps the choice from flipping as
    /// the card's wider field unwraps the text.
    static func form(text: String, textHeight: CGFloat, lineHeight: CGFloat) -> AgentComposerForm {
        if text.contains(where: \.isNewline) { return .card }
        return lineCount(height: textHeight, lineHeight: lineHeight) > 1 ? .card : .capsule
    }

    /// The lines a text `height` tall holds, at least one.
    static func lineCount(height: CGFloat, lineHeight: CGFloat) -> Int {
        guard lineHeight > 0, height > 0 else { return 1 }
        return max(1, Int((height / lineHeight).rounded()))
    }
}

/// What the model control says in the card: the model's name, then its reasoning effort in the secondary colour.
struct AgentModelLabel: Equatable, Sendable {
    var name: String
    /// The effort as the desktop names it ("Medium"), nil when the model takes none or none is known.
    var effort: String?

    /// Nil when there is no model to name.
    init?(name: String?, effort: String?) {
        guard let name = name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else { return nil }
        self.name = name
        self.effort = effort.map { AgentEffort.label($0) }
    }

    /// "Claude Opus 5.5, Medium", for VoiceOver.
    var accessibilityValue: String {
        [name, effort].compactMap(\.self).joined(separator: ", ")
    }
}

/// The SF Symbol that stands for a provider in the model control. The app ships no provider brand marks.
enum AgentProviderMark {
    static func symbol(_ providerId: String?) -> String {
        switch providerId?.lowercased() {
        case "claude", "claude-code", "claudecode": "sparkle"
        case "codex": "circle.hexagonpath"
        case "gemini", "gemini-cli": "sparkles"
        case "opencode": "chevron.left.forwardslash.chevron.right"
        default: "cpu"
        }
    }
}

// MARK: Composer

/// The message field: on one line a glass capsule with attach, the text, the model control (the provider's mark and a
/// chevron) and send; once the text takes more lines a card with the text on top and a toolbar row under it (attach on
/// the left; the model with its name and effort, and send on the right). Send turns into Stop while a turn runs and
/// nothing is typed.
///
/// One layout places the same text field in both forms, so it keeps its focus, its text and its caret through the
/// change, which is animated.
struct AgentComposer<ModelControl: View>: View {
    @Binding var text: String
    var placeholder: String
    var isRunning = false
    /// A message or a Stop is on its way.
    var isSending = false
    /// Whether a message can be sent at all, such as once a provider is chosen.
    var canSend = true
    var onSend: () -> Void
    var onStop: () -> Void = {}
    /// Opens the photo and video picker for a project material attachment.
    var onPickMedia: (() -> Void)? = nil
    /// Freezes the preview's frame to mark an area of it; nil while there is no picture to mark.
    var onMarkFrame: (() -> Void)? = nil
    /// The model control, in the compact form in the capsule and the wide form in the card.
    @ViewBuilder var modelControl: (AgentComposerForm) -> ModelControl
    @FocusState private var isFocused: Bool
    @State private var textHeight: CGFloat = 0
    @State private var lineHeight: CGFloat = 0

    private var textIsEmpty: Bool { text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    private var form: AgentComposerForm {
        AgentComposerForm.form(text: text, textHeight: textHeight, lineHeight: lineHeight)
    }

    var body: some View {
        let form = form
        AgentComposerLayout(form: form) {
            Menu {
                if let onPickMedia {
                    Button("Photos or Videos", systemImage: "photo.on.rectangle.angled") { onPickMedia() }
                }
                if let onMarkFrame {
                    Button("Mark an Area of the Frame", systemImage: "viewfinder") { onMarkFrame() }
                }
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: 20, weight: .medium))
                    .foregroundStyle(BeutlTheme.textPrimary)
                    .frame(width: 44, height: 44)
                    .contentShape(.rect)
            }
            .menuOrder(.fixed)
            .disabled(onPickMedia == nil && onMarkFrame == nil)
            .accessibilityLabel("Attach")
            .layoutValue(key: AgentComposerSlot.self, value: .add)

            TextField(placeholder, text: $text, axis: .vertical)
                .font(.body)
                .lineLimit(1...8)
                .focused($isFocused)
                .foregroundStyle(BeutlTheme.textPrimary)
                .tint(BeutlTheme.accent)
                .layoutValue(key: AgentComposerSlot.self, value: .field)

            // A stack, so that a missing control still takes its slot.
            ZStack { modelControl(form) }
                .layoutValue(key: AgentComposerSlot.self, value: .model)

            sendButton
                .layoutValue(key: AgentComposerSlot.self, value: .send)

            probe
                .layoutValue(key: AgentComposerSlot.self, value: .probe)
        }
        .foregroundStyle(BeutlTheme.textSecondary)
        .glassEffect(.regular, in: .rect(cornerRadius: form == .card ? 26 : 24, style: .continuous))
        .animation(.spring(duration: 0.32, bounce: 0.12), value: form)
    }

    /// The text measured, unseen, at the capsule field's width, and one line of it, to tell how many lines it takes.
    private var probe: some View {
        ZStack(alignment: .topLeading) {
            Text(text.isEmpty ? " " : text)
                .font(.body)
                .fixedSize(horizontal: false, vertical: true)
                .onGeometryChange(for: CGFloat.self, of: \.size.height) { textHeight = $0 }
            Text(verbatim: "X")
                .font(.body)
                .fixedSize()
                .onGeometryChange(for: CGFloat.self, of: \.size.height) { lineHeight = $0 }
        }
        .opacity(0)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private var sendButton: some View {
        let stops = isRunning && textIsEmpty
        let isActive = stops || (!textIsEmpty && canSend)
        Button {
            if stops { onStop() } else { onSend() }
        } label: {
            ZStack {
                if isSending {
                    ProgressView().controlSize(.small).tint(.white)
                } else {
                    Image(systemName: stops ? "stop.fill" : "arrow.up")
                        .font(.system(size: stops ? 13 : 16, weight: .bold))
                        .foregroundStyle(.white.opacity(isActive ? 1 : 0.35))
                        .contentTransition(.symbolEffect(.replace))
                }
            }
            .frame(width: 34, height: 34)
            .background(stops ? BeutlTheme.danger : (isActive ? BeutlTheme.accent : Color.white.opacity(0.1)),
                        in: .circle)
            .frame(width: 44, height: 44)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(isSending || !isActive)
        .animation(.snappy(duration: 0.2), value: isActive)
        .animation(.snappy(duration: 0.2), value: stops)
        .accessibilityLabel(stops ? "Stop turn" : "Send")
    }
}

/// Which part of the composer a view is, for its layout.
enum AgentComposerSlot: LayoutValueKey {
    case add, field, model, dictate, send, probe

    static let defaultValue: AgentComposerSlot = .probe
}

/// Places the composer's parts in a capsule or a card. Pure arithmetic on the parts' sizes, so the change between the
/// forms is a change of frames that SwiftUI animates, with every part, the text field above all, kept.
struct AgentComposerLayout: Layout {
    var form: AgentComposerForm

    /// Space around the buttons inside the glass.
    static let inset: CGFloat = 2
    /// Between attach and the text in the capsule, and between the text and the model control.
    static let fieldGap: CGFloat = 4
    /// The compact model control's width: the mark and the chevron.
    static let compactModelWidth: CGFloat = 54
    /// Around the text in the card.
    static let cardTextInsets = EdgeInsets(top: 14, leading: 18, bottom: 6, trailing: 18)

    /// The width of the capsule's text field in a composer `width` wide, given its buttons' widths.
    static func capsuleFieldWidth(
        width: CGFloat, addWidth: CGFloat, modelWidth: CGFloat, dictateWidth: CGFloat, sendWidth: CGFloat
    ) -> CGFloat {
        let trailing = modelWidth > 0 ? modelWidth : fieldGap
        return max(0, width - inset * 2 - addWidth - fieldGap - trailing - dictateWidth - sendWidth)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 360
        return CGSize(width: width, height: frames(width: width, subviews: subviews).height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let frames = frames(width: bounds.width, subviews: subviews)
        for (index, frame) in frames.rects.enumerated() {
            subviews[index].place(
                at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                proposal: ProposedViewSize(frame.size))
        }
    }

    private func frames(width: CGFloat, subviews: Subviews) -> (rects: [CGRect], height: CGFloat) {
        func index(_ slot: AgentComposerSlot) -> Int? { subviews.firstIndex { $0[AgentComposerSlot.self] == slot } }
        func size(_ slot: AgentComposerSlot, _ proposal: ProposedViewSize = .unspecified) -> CGSize {
            index(slot).map { subviews[$0].sizeThatFits(proposal) } ?? .zero
        }
        let button: CGFloat = 44
        let add = size(.add), dictate = size(.dictate), send = size(.send)
        let model = size(.model)
        let hasModel = model.width > 0
        let modelWidth = hasModel ? Self.compactModelWidth : 0
        let capsuleField = Self.capsuleFieldWidth(
            width: width, addWidth: add.width, modelWidth: modelWidth, dictateWidth: dictate.width,
            sendWidth: send.width)

        var rects = Array(repeating: CGRect.zero, count: subviews.count)
        func set(_ slot: AgentComposerSlot, _ rect: CGRect) {
            if let index = index(slot) { rects[index] = rect }
        }
        // Measured a little narrower than the field, so that the card comes before the field wraps in the capsule.
        set(.probe, CGRect(x: 0, y: 0, width: max(0, capsuleField - 2), height: 0))

        switch form {
        case .capsule:
            let fieldHeight = size(.field, ProposedViewSize(width: capsuleField, height: nil)).height
            let height = max(button, fieldHeight + 8) + Self.inset * 2
            let mid = height / 2
            var x = Self.inset
            set(.add, CGRect(x: x, y: mid - add.height / 2, width: add.width, height: add.height))
            x += add.width + Self.fieldGap
            set(.field, CGRect(x: x, y: mid - fieldHeight / 2, width: capsuleField, height: fieldHeight))
            var right = width - Self.inset - send.width
            set(.send, CGRect(x: right, y: mid - send.height / 2, width: send.width, height: send.height))
            right -= dictate.width
            set(.dictate, CGRect(x: right, y: mid - dictate.height / 2, width: dictate.width, height: dictate.height))
            right -= modelWidth
            set(.model, CGRect(x: right, y: mid - model.height / 2, width: modelWidth, height: model.height))
            return (rects, height)
        case .card:
            let insets = Self.cardTextInsets
            let fieldWidth = max(0, width - insets.leading - insets.trailing)
            let fieldHeight = size(.field, ProposedViewSize(width: fieldWidth, height: nil)).height
            set(.field, CGRect(x: insets.leading, y: insets.top, width: fieldWidth, height: fieldHeight))
            let rowTop = insets.top + fieldHeight + insets.bottom
            let height = rowTop + button + Self.inset
            let mid = rowTop + button / 2
            set(.add, CGRect(x: Self.inset, y: mid - add.height / 2, width: add.width, height: add.height))
            var right = width - Self.inset - send.width
            set(.send, CGRect(x: right, y: mid - send.height / 2, width: send.width, height: send.height))
            right -= dictate.width
            set(.dictate, CGRect(x: right, y: mid - dictate.height / 2, width: dictate.width, height: dictate.height))
            let room = max(0, right - (Self.inset + add.width + Self.fieldGap))
            let wide = hasModel ? min(model.width, room) : 0
            right -= wide
            set(.model, CGRect(x: right, y: mid - model.height / 2, width: wide, height: model.height))
            return (rects, height)
        }
    }
}

// MARK: Model control

/// The model control's face: the provider's mark and a chevron in the capsule; the mark, the model's name, its effort
/// in the secondary colour and the chevron in the card.
struct AgentModelControlLabel: View {
    var providerId: String?
    var label: AgentModelLabel?
    var form: AgentComposerForm

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: AgentProviderMark.symbol(providerId))
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(BeutlTheme.accentBright)
            if form == .card, let label {
                Text(label.name)
                    .foregroundStyle(BeutlTheme.textPrimary)
                    .lineLimit(1)
                    .layoutPriority(1)
                if let effort = label.effort {
                    Text(effort)
                        .foregroundStyle(BeutlTheme.textSecondary)
                        .lineLimit(1)
                        .padding(.leading, 4)
                }
            }
            Image(systemName: "chevron.down")
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(BeutlTheme.textSecondary)
                .padding(.leading, 1)
        }
        .font(.subheadline.weight(.medium))
        .padding(.horizontal, 8)
        .frame(minWidth: form == .capsule ? AgentComposerLayout.compactModelWidth : nil, minHeight: 44)
        .contentShape(.rect)
    }
}

/// The composer's model control in a thread: the model and effort the thread runs on, to read, not to change.
struct ThreadModelMenu: View {
    var providerId: String?
    let modelName: String
    var effort: String?
    var form: AgentComposerForm

    var body: some View {
        let label = AgentModelLabel(name: modelName, effort: effort)
        Menu {
            Text(modelName)
            if let effort { Text(AgentEffort.label(effort)) }
        } label: {
            AgentModelControlLabel(providerId: providerId, label: label, form: form)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Model")
        .accessibilityValue(label?.accessibilityValue ?? modelName)
    }
}
