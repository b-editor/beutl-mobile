import SwiftUI

/// Stands in for the agent screen of a project until that screen is built.
struct AgentPlaceholderView: View {
    let project: RemoteProject

    var body: some View {
        ContentUnavailableView {
            Label("Agent", systemImage: "sparkles")
        } description: {
            Text("The agent conversation for \(project.name) will appear here.")
        }
        .foregroundStyle(BeutlTheme.textSecondary)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(BeutlTheme.background)
        .navigationTitle(project.name)
        .navigationBarTitleDisplayMode(.inline)
    }
}
