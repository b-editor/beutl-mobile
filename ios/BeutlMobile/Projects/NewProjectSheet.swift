import SwiftUI

/// The `+` sheet on the project list: pick a template, name the project, and create it on the desktop.
struct NewProjectSheet: View {
    @Bindable var model: ProjectListModel
    let isOffline: Bool
    let onCreated: (RemoteProject) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var selectedTemplateId: String?
    @State private var isSubmitting = false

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

    var body: some View {
        NavigationStack {
            Form {
                if isOffline {
                    Section {
                        Label("Desktop is offline. Connect to create a project.", systemImage: "moon.zzz")
                            .foregroundStyle(BeutlTheme.textSecondary)
                    }
                } else {
                    Section {
                        TextField("Project Name", text: $name)
                            .textInputAutocapitalization(.words)
                            .autocorrectionDisabled()
                        Text("Leave this blank to let the desktop pick the first free name.")
                            .font(.footnote)
                            .foregroundStyle(BeutlTheme.textTertiary)
                    } header: {
                        Text("Name")
                    }

                    if model.isLoadingTemplates && model.templates.isEmpty {
                        Section {
                            HStack(spacing: 10) {
                                ProgressView()
                                Text("Loading templates…")
                                    .foregroundStyle(BeutlTheme.textSecondary)
                            }
                        }
                    }
                    if let error = model.templateError {
                        Section {
                            VStack(alignment: .leading, spacing: 10) {
                                Label(error, systemImage: "exclamationmark.triangle.fill")
                                    .foregroundStyle(BeutlTheme.missing)
                                Button("Try Again") {
                                    Task { await loadTemplatesAndSelectDefault() }
                                }
                                .buttonStyle(.glassProminent)
                            }
                        }
                    }
                    if !builtInTemplates.isEmpty {
                        Section("Templates") {
                            ForEach(builtInTemplates, id: \.id) { template in
                                templateRow(template)
                            }
                        }
                    }
                    if !userTemplates.isEmpty {
                        Section("My Templates") {
                            ForEach(userTemplates, id: \.id) { template in
                                templateRow(template)
                            }
                        }
                    }
                    if model.templates.isEmpty && !model.isLoadingTemplates && model.templateError == nil {
                        Section {
                            Text("No project templates were found on the desktop.")
                                .foregroundStyle(BeutlTheme.textSecondary)
                        }
                    }

                    if let error = model.createError {
                        Section {
                            VStack(alignment: .leading, spacing: 10) {
                                Label(error, systemImage: "exclamationmark.triangle.fill")
                                    .foregroundStyle(BeutlTheme.missing)
                                if model.createOutcomeUnknown {
                                    Button("Refresh Projects") {
                                        Task {
                                            await model.refresh()
                                            dismiss()
                                        }
                                    }
                                    .buttonStyle(.glassProminent)
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("New Project")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .disabled(isSubmitting)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(isSubmitting ? "Creating…" : "Create") {
                        Task { await create() }
                    }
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

    private func templateRow(_ template: RemoteProjectTemplate) -> some View {
        let isSelected = selectedTemplateId == template.id
        return Button {
            selectedTemplateId = template.id
            model.createError = nil
        } label: {
            HStack(spacing: 12) {
                Image(systemName: icon(for: template))
                    .font(.title2)
                    .foregroundStyle(isSelected ? BeutlTheme.accent : AgentPalette.muted)
                    .frame(width: 36)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(template.name)
                        .foregroundStyle(BeutlTheme.textPrimary)
                    Text(summary(for: template))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(BeutlTheme.textSecondary)
                }
                Spacer(minLength: 0)
                if isSelected {
                    Image(systemName: "checkmark")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(BeutlTheme.accent)
                        .accessibilityHidden(true)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityValue(isSelected ? String(localized: "Selected") : "")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func icon(for template: RemoteProjectTemplate) -> String {
        if template.width == template.height { return "square" }
        return template.width > template.height ? "rectangle" : "rectangle.portrait"
    }

    private func summary(for template: RemoteProjectTemplate) -> String {
        let size = "\(template.width)×\(template.height)"
        let rate = "\(template.frameRate) fps"
        return [template.frameLabel, size, rate].compactMap(\.self).joined(separator: " · ")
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
