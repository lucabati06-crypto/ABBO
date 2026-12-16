import SwiftUI

/// Type scale (spec §6). System font is SF Pro on Apple platforms and scales with Dynamic Type.
enum ABBOFont {
    static let largeTitle = Font.system(.largeTitle, design: .default).weight(.bold)
    static let title = Font.system(.title2, design: .default).weight(.semibold)
    static let headline = Font.system(.headline)
    static let body = Font.system(.body)
    static let callout = Font.system(.callout)
    static let caption = Font.system(.caption)
}

/// The product name, always in spaced capitals: A B B O.
struct ABBOWordmark: View {
    var size: CGFloat = 22

    var body: some View {
        Text("ABBO")
            .font(.system(size: size, weight: .bold))
            .tracking(size * 0.55)
            .foregroundStyle(ABBOColor.primaryText)
            .accessibilityLabel("ABBO")
    }
}

/// Spacing and corner tokens, in points.
enum ABBOSpacing {
    static let xs: CGFloat = 4
    static let s: CGFloat = 8
    static let m: CGFloat = 16
    static let l: CGFloat = 24
    static let xl: CGFloat = 32
    static let cornerSmall: CGFloat = 12
    static let cornerLarge: CGFloat = 20
}
