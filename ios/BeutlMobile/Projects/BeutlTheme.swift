import SwiftUI

/// Colours of Beutl's DarkBorder theme, which the app matches.
enum BeutlTheme {
    static let accent = Color(hex: 0x2563EB)
    static let background = Color(hex: 0x0E0E0F)
    static let surface = Color(hex: 0x17181A)
    static let strokeStrong = Color(hex: 0x333437)
    static let stroke = Color(hex: 0x222327)
    static let textPrimary = Color(hex: 0xEAEBED)
    static let textSecondary = Color(hex: 0x9FA0A4)
    static let textTertiary = Color(hex: 0x63656A)
    /// Waiting for the user.
    static let attention = Color(hex: 0xF59E0B)
    static let missing = Color(hex: 0xEF4444)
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
