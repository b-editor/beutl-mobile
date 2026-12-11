import AuthenticationServices
import SwiftUI

/// Shown while no account is signed in.
struct SignInView: View {
    @Environment(AccountSession.self) private var account
    @Environment(\.webAuthenticationSession) private var webAuthenticationSession

    var body: some View {
        VStack(spacing: 28) {
            Spacer()
            Image(.beutlMark)
                .resizable()
                .frame(width: 88, height: 88)
                .clipShape(.rect(cornerRadius: 20))
                .accessibilityHidden(true)
            VStack(spacing: 10) {
                Text("Control Beutl from your phone")
                    .font(.title2.bold())
                Text("Sign in with the Beutl account you use on your desktop, then approve this device in Beutl.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            .multilineTextAlignment(.center)
            Spacer()
            VStack(spacing: 12) {
                if let error = account.signInError {
                    Text(error)
                        .font(.footnote)
                        .foregroundStyle(BeutlTheme.warning)
                }
                Button {
                    Task { await signIn() }
                } label: {
                    Group {
                        if account.state == .signingIn {
                            ProgressView()
                        } else {
                            Text("Sign in with Beutl")
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                }
                .buttonStyle(.borderedProminent)
                .disabled(account.state == .signingIn)
                Text(account.server.origin.host() ?? "")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(24)
        .frame(maxWidth: 440)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func signIn() async {
        await account.signIn(deviceName: UIDevice.current.name) { url in
            try await webAuthenticationSession.authenticate(
                using: url,
                callback: .customScheme(BeutlServer.callbackScheme),
                preferredBrowserSession: nil,
                additionalHeaderFields: [:])
        }
    }
}
