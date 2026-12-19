import SwiftUI

/// The project's threads, opened from the title: start a new one, or switch to another with its state, model and last
/// activity in view.
struct ThreadListSheet: View {
    let model: AgentProjectModel
    var isReadOnly = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Button {
                        model.beginNewThread()
                        dismiss()
                    } label: {
                        HStack(spacing: 12) {
                            IconTile(symbol: "square.and.pencil", tint: BeutlTheme.accentBright, size: 34)
                            Text("New Thread")
                                .font(.body.weight(.semibold))
                                .foregroundStyle(BeutlTheme.textPrimary)
                            Spacer(minLength: 0)
                            if model.selection == .newThread {
                                selectedMark
                            }
                        }
                    }
                    .disabled(isReadOnly)
                    .accessibilityAddTraits(model.selection == .newThread ? .isSelected : [])
                }
                .listRowBackground(BeutlTheme.surface)

                if !model.threads.isEmpty {
                    Section {
                        ForEach(model.threads, id: \.id) { thread in
                            let row = AgentThreadRow(thread: thread)
                            Button {
                                model.select(threadId: row.id)
                                dismiss()
                            } label: {
                                ThreadListRow(row: row, isSelected: model.selectedThreadId == row.id)
                            }
                            .accessibilityAddTraits(model.selectedThreadId == row.id ? .isSelected : [])
                        }
                    } header: {
                        Text("Threads")
                    } footer: {
                        if model.hasMoreThreads {
                            Text("Older threads are on the desktop.")
                        }
                    }
                    .listRowBackground(BeutlTheme.surface)
                }
            }
            .scrollContentBackground(.hidden)
            .background(BeutlTheme.background)
            .navigationTitle("Threads")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done", systemImage: "checkmark") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private var selectedMark: some View {
        Image(systemName: "checkmark")
            .font(.body.weight(.semibold))
            .foregroundStyle(BeutlTheme.accentBright)
            .accessibilityHidden(true)
    }
}

/// A thread in the list: its state, title, model and last activity.
struct ThreadListRow: View {
    let row: AgentThreadRow
    var isSelected = false

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            ThreadStateIcon(row: row)
            VStack(alignment: .leading, spacing: 3) {
                Text(row.title)
                    .font(.body.weight(row.isUnread ? .semibold : .regular))
                    .foregroundStyle(BeutlTheme.textPrimary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                HStack(spacing: 6) {
                    switch row.badge {
                    case .needsApproval:
                        Text("Needs approval").foregroundStyle(BeutlTheme.attention)
                    case .working:
                        Text("Working").foregroundStyle(BeutlTheme.working)
                    case .idle:
                        EmptyView()
                    }
                    if row.badge != .idle { Text(verbatim: "·") }
                    Text(row.providerLine)
                        .lineLimit(1)
                    if let activity = row.lastActivity {
                        Text(verbatim: "·")
                        Text(activity, format: .relative(presentation: .named, unitsStyle: .abbreviated))
                            .lineLimit(1)
                    }
                }
                .font(.caption)
                .foregroundStyle(BeutlTheme.textSecondary)
            }
            Spacer(minLength: 0)
            if isSelected {
                Image(systemName: "checkmark")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(BeutlTheme.accentBright)
                    .padding(.top, 2)
            } else if row.isUnread {
                Circle()
                    .fill(BeutlTheme.accentBright)
                    .frame(width: 9, height: 9)
                    .padding(.top, 6)
                    .accessibilityLabel("Unread")
            }
        }
        .padding(.vertical, 2)
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }
}

/// A thread's state as the leading icon of its row: waiting, working, or the agent's mark when idle.
struct ThreadStateIcon: View {
    let row: AgentThreadRow

    var body: some View {
        Group {
            switch row.badge {
            case .needsApproval:
                IconTile(symbol: "hand.raised.fill", tint: BeutlTheme.attention, size: 34)
            case .working:
                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(BeutlTheme.working.opacity(0.14))
                    PulseDot(color: BeutlTheme.working, size: 9)
                }
                .frame(width: 34, height: 34)
            case .idle:
                IconTile(
                    symbol: AgentProviderMark.symbol(row.thread.provider), tint: BeutlTheme.textSecondary, size: 34)
            }
        }
        .accessibilityHidden(true)
    }
}
