import SwiftUI

/// Says at the top of the project list that everything shown is made up, and leaves the demo. Hidden outside of it.
struct DemoBanner: View {
    @Environment(DemoMode.self) private var demo: DemoMode?

    var body: some View {
        if let demo, demo.isActive {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .top, spacing: 12) {
                    IconTile(symbol: "theatermasks.fill", size: 38)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("This is a demo")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(BeutlTheme.textPrimary)
                        Text("The desktops, projects and replies are made up. Nothing you do here leaves this device.")
                            .font(.footnote)
                            .foregroundStyle(BeutlTheme.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                }
                Button("Leave Demo") { demo.end() }
                    .buttonStyle(.beutl(.secondary, size: .compact))
                    .padding(.leading, 50)
            }
            .padding(14)
            .frame(maxWidth: 640, alignment: .leading)
            .beutlCard(radius: BeutlTheme.Radius.large)
        }
    }
}
