import SwiftUI

/// The app's design tokens. The neutrals match Beutl's default DarkBorder theme on the desktop; the accent is Beutl's
/// blue. See `docs/design-spec.md` §2.
enum BeutlTheme {
    // MARK: Brand

    /// Beutl's blue: primary actions, the current choice, selection.
    static let accent = Color(hex: 0x2563EB)
    /// The accent lifted for text and glyphs on dark surfaces, where the brand blue reads too dim.
    static let accentBright = Color(hex: 0x5B95F9)

    // MARK: Neutrals

    /// The app background.
    static let background = Color(hex: 0x0E0E0F)
    /// Cards and grouped content.
    static let surface = Color(hex: 0x17181A)
    /// Content raised on a card or the background: the user's bubble, fields, option rows.
    static let surfaceRaised = Color(hex: 0x1F2023)
    /// Pressed and selected raised content.
    static let surfaceHigh = Color(hex: 0x2A2B2F)
    /// Hairlines around cards and the player.
    static let border = Color.white.opacity(0.08)
    /// A hairline that has to read over a picture or a raised surface.
    static let borderStrong = Color.white.opacity(0.14)
    static let strokeStrong = Color(hex: 0x333437)
    static let stroke = Color(hex: 0x222327)

    // MARK: Text

    static let textPrimary = Color(hex: 0xEAEBED)
    static let textSecondary = Color(hex: 0x9FA0A4)
    static let textTertiary = Color(hex: 0x6B6D72)

    // MARK: Status

    /// A desktop that is online.
    static let online = Color(hex: 0x22C55E)
    /// An agent at work.
    static let working = accentBright
    /// Waiting for the user: approvals, questions, control turned off.
    static let attention = Color(hex: 0xF5A524)
    static let warning = attention
    /// Errors, destructive choices, missing projects.
    static let missing = Color(hex: 0xEF4444)
    static let danger = missing

    // MARK: Shape

    enum Radius {
        /// Chips and small thumbnails.
        static let small: CGFloat = 10
        /// Thumbnails, fields, option rows.
        static let medium: CGFloat = 14
        /// Cards and the player.
        static let large: CGFloat = 20
        /// Sheets and the composer card.
        static let extraLarge: CGFloat = 28
    }

    /// The page margin on a phone and on an iPad.
    static func margin(_ sizeClass: UserInterfaceSizeClass?) -> CGFloat {
        sizeClass == .regular ? 20 : 16
    }

    // MARK: Motion

    /// Content that appears or goes away: cards over the composer, banners, chips.
    static let appear = Animation.smooth(duration: 0.28)
    /// A control that changes shape, such as the composer or the stage.
    static let morph = Animation.spring(duration: 0.38, bounce: 0.12)
}

extension Color {
    init(hex: UInt32) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255)
    }
}
