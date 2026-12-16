import Foundation

public enum AppearanceMode: String, Codable, Sendable, CaseIterable {
    case light, dark, automatic
}

public enum CalendarViewMode: String, Codable, Sendable, CaseIterable {
    case day, week, month, year
}

public enum PersonalityStyle: String, Codable, Sendable, CaseIterable {
    /// Adapts tone to context (spec §27).
    case adaptive
    case concise
    case friendly
}

/// Persistent user preferences (spec §59). Every field can also be changed through chat (spec §60).
/// Decoding tolerates missing fields so preferences saved by older versions keep working.
public struct UserPreferences: Codable, Hashable, Sendable {
    public var displayName: String = ""
    /// BCP-47 codes. English is the default (spec §9).
    public var interfaceLanguage: String = "en"
    public var notificationLanguage: String = "en"
    public var detectConversationLanguage: Bool = true
    public var timeZoneID: String = TimeZone.current.identifier
    public var uses24HourClock: Bool = true
    /// Gregorian weekday, 1 = Sunday, 2 = Monday.
    public var firstWeekday: Int = 2
    public var dateFormat: String = "dd/MM/yyyy"
    public var appearance: AppearanceMode = .automatic
    public var reduceMotion: Bool = false
    public var defaultCalendarView: CalendarViewMode = .day

    /// When true, ABBO asks for a duration when the user gives none (spec §30).
    public var askForEventDuration: Bool = true
    public var defaultAlerts: [AlertRule] = [.standard]
    public var notificationsEnabled: Bool = true
    public var learnPreferences: Bool = true
    public var personality: PersonalityStyle = .adaptive
    public var onboardingCompleted: Bool = false

    public var voiceIdentifier: String? = nil
    public var speechRate: Double = 0.5
    public var speakReplies: Bool = false

    public var assistantModel: String = "claude-haiku-5-5"
    public var complexAssistantModel: String = "claude-sonnet-5-5"
    public var monthlySpendCapUSD: Double = 10
    /// Only send the assistant the calendar window it needs (spec §66).
    public var assistantContextDays: Int = 14

    public var weeklySummaryNotification: Bool = false
    /// Ask for Touch ID or the Mac password when ABBO opens (spec §65). Never blocks alerts.
    public var requireUnlock: Bool = false
    public var showSensitiveInNotifications: Bool = true
    public var automaticBackups: Bool = true
    public var updatedAt: Date = Date()

    public init(
        displayName: String = "",
        interfaceLanguage: String = "en",
        notificationLanguage: String = "en",
        timeZoneID: String = TimeZone.current.identifier,
        uses24HourClock: Bool = true,
        firstWeekday: Int = 2,
        appearance: AppearanceMode = .automatic,
        askForEventDuration: Bool = true,
        defaultAlerts: [AlertRule] = [.standard],
        onboardingCompleted: Bool = false,
        updatedAt: Date = Date()
    ) {
        self.displayName = displayName
        self.interfaceLanguage = interfaceLanguage
        self.notificationLanguage = notificationLanguage
        self.timeZoneID = timeZoneID
        self.uses24HourClock = uses24HourClock
        self.firstWeekday = firstWeekday
        self.appearance = appearance
        self.askForEventDuration = askForEventDuration
        self.defaultAlerts = defaultAlerts
        self.onboardingCompleted = onboardingCompleted
        self.updatedAt = updatedAt
    }

    public var timeZone: TimeZone {
        TimeZone(identifier: timeZoneID) ?? .current
    }

    private enum CodingKeys: String, CodingKey {
        case displayName, interfaceLanguage, notificationLanguage, detectConversationLanguage, timeZoneID
        case uses24HourClock, firstWeekday, dateFormat, appearance, reduceMotion, defaultCalendarView
        case askForEventDuration, defaultAlerts, notificationsEnabled, learnPreferences, personality, onboardingCompleted
        case voiceIdentifier, speechRate, speakReplies
        case assistantModel, complexAssistantModel, monthlySpendCapUSD, assistantContextDays
        case weeklySummaryNotification, requireUnlock, showSensitiveInNotifications, automaticBackups, updatedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func value<T: Decodable>(_ key: CodingKeys, _ fallback: T) -> T {
            (try? c.decodeIfPresent(T.self, forKey: key)) ?? fallback
        }
        let d = UserPreferences()
        displayName = value(.displayName, d.displayName)
        interfaceLanguage = value(.interfaceLanguage, d.interfaceLanguage)
        notificationLanguage = value(.notificationLanguage, d.notificationLanguage)
        detectConversationLanguage = value(.detectConversationLanguage, d.detectConversationLanguage)
        timeZoneID = value(.timeZoneID, d.timeZoneID)
        uses24HourClock = value(.uses24HourClock, d.uses24HourClock)
        firstWeekday = value(.firstWeekday, d.firstWeekday)
        dateFormat = value(.dateFormat, d.dateFormat)
        appearance = value(.appearance, d.appearance)
        reduceMotion = value(.reduceMotion, d.reduceMotion)
        defaultCalendarView = value(.defaultCalendarView, d.defaultCalendarView)
        askForEventDuration = value(.askForEventDuration, d.askForEventDuration)
        defaultAlerts = value(.defaultAlerts, d.defaultAlerts)
        notificationsEnabled = value(.notificationsEnabled, d.notificationsEnabled)
        learnPreferences = value(.learnPreferences, d.learnPreferences)
        personality = value(.personality, d.personality)
        onboardingCompleted = value(.onboardingCompleted, d.onboardingCompleted)
        voiceIdentifier = value(.voiceIdentifier, d.voiceIdentifier)
        speechRate = value(.speechRate, d.speechRate)
        speakReplies = value(.speakReplies, d.speakReplies)
        assistantModel = value(.assistantModel, d.assistantModel)
        complexAssistantModel = value(.complexAssistantModel, d.complexAssistantModel)
        monthlySpendCapUSD = value(.monthlySpendCapUSD, d.monthlySpendCapUSD)
        assistantContextDays = value(.assistantContextDays, d.assistantContextDays)
        weeklySummaryNotification = value(.weeklySummaryNotification, d.weeklySummaryNotification)
        requireUnlock = value(.requireUnlock, d.requireUnlock)
        showSensitiveInNotifications = value(.showSensitiveInNotifications, d.showSensitiveInNotifications)
        automaticBackups = value(.automaticBackups, d.automaticBackups)
        updatedAt = value(.updatedAt, d.updatedAt)
    }
}
