import Foundation

public enum AppearanceMode: String, Codable, Sendable, CaseIterable {
    case light, dark, automatic
}

/// Persistent user preferences (spec §59). Every field can also be changed through chat (spec §60).
public struct UserPreferences: Codable, Hashable, Sendable {
    public var displayName: String
    /// BCP-47 codes. English is the default (spec §9).
    public var interfaceLanguage: String
    public var notificationLanguage: String
    public var detectConversationLanguage: Bool
    public var timeZoneID: String
    public var uses24HourClock: Bool
    /// Gregorian weekday, 1 = Sunday, 2 = Monday.
    public var firstWeekday: Int
    public var appearance: AppearanceMode
    public var reduceMotion: Bool

    /// When true, ABBO asks for a duration when the user gives none (spec §30).
    public var askForEventDuration: Bool
    public var defaultAlerts: [AlertRule]
    public var learnPreferences: Bool
    public var onboardingCompleted: Bool
    public var updatedAt: Date

    public init(
        displayName: String = "",
        interfaceLanguage: String = "en",
        notificationLanguage: String = "en",
        detectConversationLanguage: Bool = true,
        timeZoneID: String = TimeZone.current.identifier,
        uses24HourClock: Bool = true,
        firstWeekday: Int = 2,
        appearance: AppearanceMode = .automatic,
        reduceMotion: Bool = false,
        askForEventDuration: Bool = true,
        defaultAlerts: [AlertRule] = [.standard],
        learnPreferences: Bool = true,
        onboardingCompleted: Bool = false,
        updatedAt: Date = Date()
    ) {
        self.displayName = displayName
        self.interfaceLanguage = interfaceLanguage
        self.notificationLanguage = notificationLanguage
        self.detectConversationLanguage = detectConversationLanguage
        self.timeZoneID = timeZoneID
        self.uses24HourClock = uses24HourClock
        self.firstWeekday = firstWeekday
        self.appearance = appearance
        self.reduceMotion = reduceMotion
        self.askForEventDuration = askForEventDuration
        self.defaultAlerts = defaultAlerts
        self.learnPreferences = learnPreferences
        self.onboardingCompleted = onboardingCompleted
        self.updatedAt = updatedAt
    }

    public var timeZone: TimeZone {
        TimeZone(identifier: timeZoneID) ?? .current
    }
}
