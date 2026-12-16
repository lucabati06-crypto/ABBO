import SwiftUI
import ABBOCore

struct PrimaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(ABBOFont.headline)
            .foregroundStyle(ABBOColor.primaryButtonText)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(ABBOColor.primaryButton))
            .opacity(configuration.isPressed ? 0.8 : 1)
    }
}

struct SecondaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(ABBOFont.callout)
            .foregroundStyle(ABBOColor.primaryText)
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
            .background(Capsule().stroke(ABBOColor.border))
            .contentShape(Capsule())
            .opacity(configuration.isPressed ? 0.6 : 1)
    }
}

struct CategoryDot: View {
    let color: Color
    var size: CGFloat = 10
    var body: some View {
        Circle().fill(color).frame(width: size, height: size).accessibilityHidden(true)
    }
}

/// A rounded panel with a light border, used for cards and sections.
struct Card<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: ABBOSpacing.s) { content }
            .padding(ABBOSpacing.m)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: ABBOSpacing.cornerLarge, style: .continuous).fill(ABBOColor.background))
            .overlay(RoundedRectangle(cornerRadius: ABBOSpacing.cornerLarge, style: .continuous).stroke(ABBOColor.border))
    }
}

struct ChipPicker<Value: Hashable>: View {
    let options: [(String, Value)]
    @Binding var selection: Value

    var body: some View {
        HStack(spacing: ABBOSpacing.s) {
            ForEach(options, id: \.1) { option in
                let selected = option.1 == selection
                Button(option.0) { selection = option.1 }
                    .buttonStyle(.plain)
                    .font(ABBOFont.callout)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 6)
                    .foregroundStyle(selected ? ABBOColor.primaryButtonText : ABBOColor.primaryText)
                    .background(Capsule().fill(selected ? ABBOColor.primaryButton : Color.clear))
                    .overlay(Capsule().stroke(selected ? Color.clear : ABBOColor.border))
                    .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
    }
}

/// Formatting helpers that respect the user's clock and time zone.
@MainActor
struct Formatters {
    let preferences: UserPreferences

    func time(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.timeZone = preferences.timeZone
        formatter.locale = Locale(identifier: preferences.interfaceLanguage)
        formatter.dateFormat = preferences.uses24HourClock ? "HH:mm" : "h:mm a"
        return formatter.string(from: date)
    }

    func time(_ date: Date, in zone: TimeZone) -> String {
        let formatter = DateFormatter()
        formatter.timeZone = zone
        formatter.dateFormat = preferences.uses24HourClock ? "HH:mm" : "h:mm a"
        return formatter.string(from: date)
    }

    func day(_ date: Date, style: String = "EEEE d MMMM") -> String {
        let formatter = DateFormatter()
        formatter.timeZone = preferences.timeZone
        formatter.locale = Locale(identifier: preferences.interfaceLanguage)
        formatter.setLocalizedDateFormatFromTemplate(style)
        return formatter.string(from: date)
    }

    func range(_ start: Date?, _ end: Date?) -> String {
        guard let start else { return "" }
        guard let end else { return time(start) }
        return "\(time(start)) – \(time(end))"
    }
}

extension AppModel {
    var format: Formatters { Formatters(preferences: preferences) }
}
