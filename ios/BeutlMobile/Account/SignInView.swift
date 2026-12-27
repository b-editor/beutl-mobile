import AuthenticationServices
import SwiftUI

/// Shown while no account is signed in: what the app does, the three steps to pair it with a desktop, the sign-in and
/// the demo.
struct SignInView: View {
    @Environment(AccountSession.self) private var account
    @Environment(DemoMode.self) private var demo: DemoMode?
    @Environment(\.webAuthenticationSession) private var webAuthenticationSession
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var glows = false

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                hero
                    .padding(.top, 56)
                steps
                    .padding(.top, 40)
            }
            .padding(.horizontal, 24)
            .frame(maxWidth: 460)
            .frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            footer
                .padding(.horizontal, 24)
                .padding(.top, 12)
                .padding(.bottom, 8)
                .frame(maxWidth: 460)
                .frame(maxWidth: .infinity)
                .background {
                    LinearGradient(
                        colors: [BeutlTheme.background.opacity(0), BeutlTheme.background],
                        startPoint: .top, endPoint: .center)
                    .ignoresSafeArea()
                }
        }
        .background {
            // A blue light behind the mark, as on Beutl's splash.
            RadialGradient(
                colors: [BeutlTheme.accent.opacity(glows ? 0.38 : 0.28), BeutlTheme.background.opacity(0)],
                center: UnitPoint(x: 0.5, y: 0.12), startRadius: 0, endRadius: 360)
                .ignoresSafeArea()
                .background(BeutlTheme.background)
        }
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.easeInOut(duration: 3.2).repeatForever()) { glows = true }
        }
    }

    private var hero: some View {
        VStack(spacing: 22) {
            Image(.beutlMark)
                .resizable()
                .frame(width: 92, height: 92)
                .clipShape(.rect(cornerRadius: 24, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 24, style: .continuous)
                        .strokeBorder(BeutlTheme.borderStrong)
                }
                .shadow(color: BeutlTheme.accent.opacity(0.5), radius: 28, y: 10)
                .accessibilityHidden(true)
            VStack(spacing: 10) {
                Text("Your edit, in your pocket")
                    .font(.largeTitle.weight(.bold))
                    .foregroundStyle(BeutlTheme.textPrimary)
                Text("Talk to the agent in Beutl on your desktop and watch the project change live, wherever you are.")
                    .font(.body)
                    .foregroundStyle(BeutlTheme.textSecondary)
            }
            .multilineTextAlignment(.center)
        }
    }

    private var steps: some View {
        VStack(alignment: .leading, spacing: 18) {
            SignInStep(
                number: 1, symbol: "person.crop.circle.fill",
                title: String(localized: "Sign in with Beutl"),
                detail: String(localized: "Use the account you use on your desktop."))
            SignInStep(
                number: 2, symbol: "desktopcomputer",
                title: String(localized: "Approve this phone"),
                detail: String(localized: "Beutl on the desktop asks once. Check that the fingerprint matches."))
            SignInStep(
                number: 3, symbol: "sparkles",
                title: String(localized: "Ask, and watch it happen"),
                detail: String(localized: "Give the agent edits, answer its questions and play the result."))
        }
        .padding(18)
        .beutlCard()
    }

    private var footer: some View {
        VStack(spacing: 12) {
            if let error = account.signInError {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.footnote)
                    .foregroundStyle(BeutlTheme.attention)
                    .multilineTextAlignment(.center)
            }
            Button {
                Task { await signIn() }
            } label: {
                BusyLabel(title: String(localized: "Sign in with Beutl"), isBusy: account.state == .signingIn)
            }
            .buttonStyle(.beutl(fills: true))
            .controlSize(.large)
            .disabled(account.state == .signingIn)
            if let demo {
                Button("Try the Demo") { demo.start() }
                    .buttonStyle(.beutl(.secondary, fills: true))
                    .disabled(account.state == .signingIn)
            }
            HStack(spacing: 6) {
                Text(account.server.origin.host() ?? "")
                Text(verbatim: "·")
                    .accessibilityHidden(true)
                Link("Privacy Policy", destination: account.server.privacyPolicyPage)
                    .foregroundStyle(BeutlTheme.textSecondary)
            }
            .font(.caption)
            .foregroundStyle(BeutlTheme.textTertiary)
        }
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

/// One step of pairing, numbered.
private struct SignInStep: View {
    let number: Int
    let symbol: String
    let title: String
    let detail: String

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            IconTile(symbol: symbol, tint: BeutlTheme.accentBright, size: 40)
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.headline)
                    .foregroundStyle(BeutlTheme.textPrimary)
                Text(detail)
                    .font(.subheadline)
                    .foregroundStyle(BeutlTheme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text("Step \(number): \(title). \(detail)"))
    }
}
