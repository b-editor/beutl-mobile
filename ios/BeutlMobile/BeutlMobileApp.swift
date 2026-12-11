import SwiftUI

@main
struct BeutlMobileApp: App {
    var body: some Scene {
        WindowGroup {
            // The fake source stands in until the remote control client (#3) provides one.
            ProjectListView(source: FakeProjectListSource.sample())
                .preferredColorScheme(.dark)
                .tint(BeutlTheme.accent)
        }
    }
}
