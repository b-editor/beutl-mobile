import SwiftUI

/// Says why the chosen desktop's projects cannot be controlled: it is offline, waits to approve this phone, has
/// control from a phone turned off, or does not trust this phone. Hidden while connected.
struct HostStatusBanner: View {
    @Environment(HostDirectory.self) private var directory

    var body: some View {
        if let content {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .top, spacing: 12) {
                    IconTile(symbol: content.symbol, tint: content.tint, size: 38)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(content.title)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(BeutlTheme.textPrimary)
                            .fixedSize(horizontal: false, vertical: true)
                        Text(content.message)
                            .font(.footnote)
                            .foregroundStyle(BeutlTheme.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                }
                if let fingerprint = content.fingerprint {
                    HStack(spacing: 10) {
                        Image(systemName: "key.fill")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(BeutlTheme.textTertiary)
                        Text(HostText.shortFingerprint(fingerprint))
                            .font(.system(.callout, design: .monospaced).weight(.semibold))
                            .foregroundStyle(BeutlTheme.textPrimary)
                            .textSelection(.enabled)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(BeutlTheme.background, in: .rect(cornerRadius: BeutlTheme.Radius.small, style: .continuous))
                    .padding(.leading, 50)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("This device's key fingerprint")
                    .accessibilityValue(fingerprint)
                }
            }
            .padding(14)
            .frame(maxWidth: 640, alignment: .leading)
            .beutlCard(
                radius: BeutlTheme.Radius.large,
                fill: LinearGradient(
                    colors: [content.tint.opacity(0.1), BeutlTheme.surface], startPoint: .topLeading,
                    endPoint: .bottomTrailing),
                stroke: content.tint.opacity(0.22))
            .transition(.opacity.combined(with: .move(edge: .top)))
        }
    }

    private struct Content {
        var symbol: String
        var tint: Color
        var title: String
        var message: String
        var fingerprint: String? = nil
    }

    private var content: Content? {
        guard let host = directory.selectedHost else {
            guard directory.hasLoaded else { return nil }
            return Content(
                symbol: "desktopcomputer", tint: BeutlTheme.textSecondary,
                title: String(localized: "No desktops yet"),
                message: String(localized: "Turn on Control from a phone in Beutl's Account settings on your desktop, signed in with this account."))
        }
        let name = host.device.name
        switch directory.controlState(of: host) {
        case .approvalPending:
            return Content(
                symbol: "lock.shield.fill", tint: BeutlTheme.accentBright,
                title: String(localized: "Waiting for approval on \(name)"),
                message: String(localized: "Allow this device in the notification on the desktop. Check that it shows the same fingerprint:"),
                fingerprint: directory.status.deviceFingerprint)
        case .controlOff:
            return Content(
                symbol: "hand.raised.fill", tint: BeutlTheme.attention,
                title: String(localized: "Control from a phone is off on \(name)"),
                message: String(localized: "Turn it on in Beutl's Account settings on the desktop."))
        case .untrusted:
            return Content(
                symbol: "xmark.shield.fill", tint: BeutlTheme.attention,
                title: String(localized: "\(name) does not trust this device"),
                message: String(localized: "The desktop denied this device. Restart Beutl on the desktop to be asked again."),
                fingerprint: directory.status.deviceFingerprint)
        case .idle, .connecting:
            guard !host.isOnline else { return nil }
            return Content(
                symbol: "moon.zzz.fill", tint: BeutlTheme.textSecondary,
                title: String(localized: "\(name) is offline"),
                message: String(localized: "Showing saved projects and threads. Open Beutl on the desktop to control it from here. \(HostText.summary(host))."))
        case .connected:
            return nil
        }
    }
}
