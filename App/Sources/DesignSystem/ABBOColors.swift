import SwiftUI

#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// ABBO's monochrome palette (spec §5). Colour is reserved for categories and states.
enum ABBOColor {
    static let background = dynamic(light: 0xFFFFFF, dark: 0x080808)
    static let secondaryBackground = dynamic(light: 0xF5F5F7, dark: 0x161616)
    static let primaryText = dynamic(light: 0x111111, dark: 0xFFFFFF)
    static let secondaryText = dynamic(light: 0x666666, dark: 0xAAAAAA)
    static let border = dynamic(light: 0xE5E5EA, dark: 0x303030)
    static let primaryButton = dynamic(light: 0x000000, dark: 0xFFFFFF)
    static let primaryButtonText = dynamic(light: 0xFFFFFF, dark: 0x000000)
    static let userBubble = dynamic(light: 0xEDEDF0, dark: 0x2A2A2C)
    static let error = Color(hex: "#FF3B30")

    private static func dynamic(light: UInt32, dark: UInt32) -> Color {
        #if canImport(UIKit)
        return Color(UIColor { traits in
            UIColor(rgb: traits.userInterfaceStyle == .dark ? dark : light)
        })
        #elseif canImport(AppKit)
        return Color(NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            return NSColor(rgb: isDark ? dark : light)
        })
        #endif
    }
}

extension Color {
    /// Builds a colour from "#RRGGBB". Falls back to grey for malformed input.
    init(hex: String) {
        let digits = hex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        let value = UInt32(digits, radix: 16) ?? 0x8E8E93
        self.init(
            red: Double((value >> 16) & 0xFF) / 255,
            green: Double((value >> 8) & 0xFF) / 255,
            blue: Double(value & 0xFF) / 255
        )
    }
}

#if canImport(UIKit)
private extension UIColor {
    convenience init(rgb: UInt32) {
        self.init(red: CGFloat((rgb >> 16) & 0xFF) / 255, green: CGFloat((rgb >> 8) & 0xFF) / 255,
                  blue: CGFloat(rgb & 0xFF) / 255, alpha: 1)
    }
}
#elseif canImport(AppKit)
private extension NSColor {
    convenience init(rgb: UInt32) {
        self.init(srgbRed: CGFloat((rgb >> 16) & 0xFF) / 255, green: CGFloat((rgb >> 8) & 0xFF) / 255,
                  blue: CGFloat(rgb & 0xFF) / 255, alpha: 1)
    }
}
#endif
