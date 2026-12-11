import SwiftUI

/// The colours of Beutl's default DarkBorder theme on the desktop.
enum BeutlTheme {
    static let accent = Color(red: 0x25 / 255, green: 0x63 / 255, blue: 0xEB / 255)
    static let background = Color(red: 0x0E / 255, green: 0x0E / 255, blue: 0x0F / 255)
    static let surface = Color(red: 0x18 / 255, green: 0x18 / 255, blue: 0x1B / 255)
    static let border = Color.white.opacity(0.09)
    static let online = Color(red: 0x22 / 255, green: 0xC5 / 255, blue: 0x5E / 255)
    static let warning = Color(red: 0xF5 / 255, green: 0x9E / 255, blue: 0x0B / 255)
}
