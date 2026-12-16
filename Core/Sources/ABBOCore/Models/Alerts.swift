import Foundation

/// How an alert presents itself (spec §38). Persistent alarms are only offered where the OS guarantees them.
public enum AlertMode: String, Codable, Sendable, CaseIterable {
    case persistentAlarm
    case sound
    case vibration
    case silent
    case disabled
}

public enum AlertTrigger: Codable, Hashable, Sendable {
    /// Minutes before the occurrence starts (or before the due date for deadlines).
    case minutesBefore(Int)
    /// A fixed moment, independent of the occurrence, such as a 05:50 wake-up.
    case at(Date)
}

public struct AlertRule: Codable, Hashable, Sendable {
    public var trigger: AlertTrigger
    public var mode: AlertMode

    public init(trigger: AlertTrigger, mode: AlertMode) {
        self.trigger = trigger
        self.mode = mode
    }

    /// Five minutes before, with sound: the standard reminder (spec §38).
    public static let standard = AlertRule(trigger: .minutesBefore(5), mode: .sound)

    /// A stable key, used to derive deterministic notification identifiers.
    public var key: String {
        switch trigger {
        case .minutesBefore(let minutes): return "b\(minutes)-\(mode.rawValue)"
        case .at(let date): return "a\(Int(date.timeIntervalSince1970))-\(mode.rawValue)"
        }
    }
}

/// Alert settings set at activity or category level. An empty `rules` array means "no alerts".
public struct AlertOverride: Codable, Hashable, Sendable {
    public var rules: [AlertRule]

    public init(rules: [AlertRule]) {
        self.rules = rules
    }

    public static let noAlerts = AlertOverride(rules: [])
}
