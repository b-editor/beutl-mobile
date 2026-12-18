import SwiftUI

/// The `+` sheet on the project list: pick a template by its shape, name the project, and create it on the desktop.
struct NewProjectSheet: View {
    @Bindable var model: ProjectListModel
    let isOffline: Bool
    let onCreated: (RemoteProject) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var selectedTemplateId: String?
    @State private var isSubmitting = false
    @FocusState private var nameFocused: Bool

    private var builtInTemplates: [RemoteProjectTemplate] {
        model.templates.filter { $0.isUserTemplate != true }
    }

    private var userTemplates: [RemoteProjectTemplate] {
        model.templates.filter { $0.isUserTemplate == true }
    }

    private var canCreate: Bool {
        !isOffline && !isSubmitting && !model.createOutcomeUnknown
            && selectedTemplateId != nil && !model.isLoadingTemplates
    }

    private let columns = [GridItem(.adaptive(minimum: 150), spacing: 12, alignment: .top)]

    var body: some View {
        NavigationStack {
            Group {
                if isOffline {
                    EmptyStateView(
                        symbol: "moon.zzz", title: String(localized: "Desktop is offline"),
                        message: String(localized: "Connect to the desktop to create a project."))
                } else {
                    form
                }
            }
            .background(BeutlTheme.background)
            .navigationTitle("New Project")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", systemImage: "xmark") { dismiss() }
                        .disabled(isSubmitting)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        Task { await create() }
                    } label: {
                        if isSubmitting {
                            ProgressView()
                        } else {
                            Text("Create")
                        }
                    }
                    .buttonStyle(.glassProminent)
                    .disabled(!canCreate)
                }
            }
            .task {
                guard !isOffline else { return }
                await loadTemplatesAndSelectDefault()
            }
        }
        .interactiveDismissDisabled(isSubmitting)
    }

    private var form: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Name")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(BeutlTheme.textSecondary)
                    TextField("Untitled Project", text: $name)
                        .font(.title3.weight(.semibold))
                        .textInputAutocapitalization(.words)
                        .autocorrectionDisabled()
                        .focused($nameFocused)
                        .submitLabel(.done)
                        .padding(.horizontal, 16)
                        .frame(height: 54)
                        .beutlCard(
                            radius: BeutlTheme.Radius.medium, fill: BeutlTheme.surface,
                            stroke: nameFocused ? BeutlTheme.accent : BeutlTheme.border)
                    Text("Leave this blank to let the desktop pick the first free name.")
                        .font(.footnote)
                        .foregroundStyle(BeutlTheme.textTertiary)
                }

                if model.isLoadingTemplates && model.templates.isEmpty {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text("Loading templates…")
                            .foregroundStyle(BeutlTheme.textSecondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 24)
                }
                if let error = model.templateError {
                    errorCard(error) {
                        Button("Try Again") {
                            Task { await loadTemplatesAndSelectDefault() }
                        }
                        .buttonStyle(.beutl(.secondary, size: .compact))
                    }
                }
                if !builtInTemplates.isEmpty {
                    templateSection(String(localized: "Templates"), templates: builtInTemplates)
                }
                if !userTemplates.isEmpty {
                    templateSection(String(localized: "My Templates"), templates: userTemplates)
                }
                if model.templates.isEmpty && !model.isLoadingTemplates && model.templateError == nil {
                    Text("No project templates were found on the desktop.")
                        .foregroundStyle(BeutlTheme.textSecondary)
                }
                if let error = model.createError {
                    errorCard(error) {
                        if model.createOutcomeUnknown {
                            Button("Refresh Projects") {
                                Task {
                                    await model.refresh()
                                    dismiss()
                                }
                            }
                            .buttonStyle(.beutl(.secondary, size: .compact))
                        }
                    }
                }
            }
            .padding(20)
        }
        .scrollDismissesKeyboard(.immediately)
    }

    private func templateSection(_ title: String, templates: [RemoteProjectTemplate]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionHeader(title: title)
            LazyVGrid(columns: columns, alignment: .leading, spacing: 12) {
                ForEach(templates, id: \.id) { template in
                    let isSelected = selectedTemplateId == template.id
                    Button {
                        selectedTemplateId = template.id
                        model.createError = nil
                    } label: {
                        TemplateCard(template: template, isSelected: isSelected)
                    }
                    .buttonStyle(CardButtonStyle())
                    .accessibilityValue(isSelected ? String(localized: "Selected") : "")
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                }
            }
        }
    }

    private func errorCard<Actions: View>(_ message: String, @ViewBuilder actions: () -> Actions) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(message, systemImage: "exclamationmark.triangle.fill")
                .font(.subheadline)
                .foregroundStyle(BeutlTheme.danger)
            actions()
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .beutlCard(radius: BeutlTheme.Radius.medium, fill: BeutlTheme.danger.opacity(0.08),
                   stroke: BeutlTheme.danger.opacity(0.3))
    }

    private func create() async {
        guard let templateId = selectedTemplateId, !isSubmitting else { return }
        isSubmitting = true
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let project = await model.createProject(
            templateId: templateId, name: trimmed.isEmpty ? nil : trimmed)
        isSubmitting = false
        if let project {
            onCreated(project)
            dismiss()
        }
    }

    private func loadTemplatesAndSelectDefault() async {
        await model.loadTemplates()
        if let selected = selectedTemplateId,
           model.templates.contains(where: { $0.id == selected }) {
            return
        }
        selectedTemplateId = model.templates.first(where: { $0.id == "builtin:landscape-hd" })?.id
            ?? model.templates.first?.id
    }
}

/// A template: its frame's shape drawn to scale, its name and its size and rate.
private struct TemplateCard: View {
    let template: RemoteProjectTemplate
    let isSelected: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: BeutlTheme.Radius.small, style: .continuous)
                    .fill(BeutlTheme.background)
                frameShape
                    .padding(14)
            }
            .frame(height: 92)
            VStack(alignment: .leading, spacing: 2) {
                Text(template.name)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(BeutlTheme.textPrimary)
                    .lineLimit(1)
                Text(format)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(BeutlTheme.textSecondary)
                    .lineLimit(1)
                Text(size)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(BeutlTheme.textTertiary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
            .padding(.horizontal, 2)
        }
        .padding(10)
        .beutlCard(
            radius: BeutlTheme.Radius.medium + 2,
            fill: isSelected ? BeutlTheme.accent.opacity(0.12) : BeutlTheme.surface,
            stroke: isSelected ? BeutlTheme.accent : BeutlTheme.border)
        .overlay(alignment: .topTrailing) {
            if isSelected {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 20))
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(.white, BeutlTheme.accent)
                    .padding(8)
                    .transition(.scale.combined(with: .opacity))
            }
        }
        .animation(.snappy(duration: 0.2), value: isSelected)
        .accessibilityElement(children: .combine)
    }

    /// The frame at its aspect ratio, fitted in the preview box.
    private var frameShape: some View {
        let ratio = template.height > 0 ? CGFloat(template.width) / CGFloat(template.height) : 16 / 9
        return RoundedRectangle(cornerRadius: 5, style: .continuous)
            .fill(
                LinearGradient(
                    colors: isSelected
                        ? [BeutlTheme.accent.opacity(0.55), BeutlTheme.accent.opacity(0.2)]
                        : [BeutlTheme.surfaceHigh, BeutlTheme.surfaceRaised],
                    startPoint: .topLeading, endPoint: .bottomTrailing))
            .overlay {
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .strokeBorder(isSelected ? BeutlTheme.accentBright : BeutlTheme.borderStrong, lineWidth: 1.5)
            }
            .aspectRatio(ratio, contentMode: .fit)
    }

    /// "16:9 · 4K", or the frame's shape when the desktop gives no label.
    private var format: String {
        if let label = template.frameLabel, !label.isEmpty { return label }
        if template.width == template.height { return String(localized: "Square") }
        return template.width > template.height ? String(localized: "Landscape") : String(localized: "Portrait")
    }

    /// "3840×2160 · 30 fps".
    private var size: String {
        "\(template.width)×\(template.height) · " + String(localized: "\(template.frameRate) fps")
    }
}
