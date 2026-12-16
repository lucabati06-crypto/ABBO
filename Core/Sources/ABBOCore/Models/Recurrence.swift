import Foundation

/// A repeating pattern (spec §34). Expanded in the activity's own time zone so wall-clock time survives DST.
public struct RecurrenceRule: Codable, Hashable, Sendable {
    public enum Frequency: String, Codable, Sendable {
        case daily, weekly, monthly, yearly
    }

    public var frequency: Frequency
    /// Every `interval` days, weeks, months or years. 1 means every one.
    public var interval: Int
    /// Gregorian weekdays (1 = Sunday … 7 = Saturday) for weekly rules. Empty means the start's weekday.
    public var weekdays: Set<Int>
    /// Last moment an occurrence may start. Inclusive.
    public var until: Date?
    /// Maximum number of occurrences, counted from the first.
    public var count: Int?
    /// Suspension periods, such as Spring Break. Occurrences starting inside are skipped.
    public var pauses: [Pause]

    public struct Pause: Codable, Hashable, Sendable {
        public var name: String?
        public var interval: DateInterval

        public init(name: String? = nil, interval: DateInterval) {
            self.name = name
            self.interval = interval
        }
    }

    public init(
        frequency: Frequency,
        interval: Int = 1,
        weekdays: Set<Int> = [],
        until: Date? = nil,
        count: Int? = nil,
        pauses: [Pause] = []
    ) {
        self.frequency = frequency
        self.interval = max(1, interval)
        self.weekdays = weekdays
        self.until = until
        self.count = count
        self.pauses = pauses
    }
}

/// A change to one occurrence of a series (spec §35). Kept permanently so sync never recreates a removed occurrence.
public struct RecurrenceException: Codable, Hashable, Sendable {
    public enum Change: Codable, Hashable, Sendable {
        case cancelled
        case rescheduled(start: Date, end: Date?)
    }

    /// The start the occurrence had before the change. Identifies the occurrence.
    public var originalStart: Date
    public var change: Change
    public var reason: String?
    public var recordedAt: Date
    public var source: ActivitySource

    public init(originalStart: Date, change: Change, reason: String? = nil, recordedAt: Date, source: ActivitySource) {
        self.originalStart = originalStart
        self.change = change
        self.reason = reason
        self.recordedAt = recordedAt
        self.source = source
    }
}

/// One concrete instance of an activity on the calendar. A non-recurring activity has exactly one.
public struct Occurrence: Hashable, Sendable, Identifiable {
    public var activity: Activity
    /// For recurring items, the start the rule produced. For single items, the activity's start.
    public var originalStart: Date?
    public var start: Date?
    public var end: Date?
    public var isRescheduledException: Bool

    public var id: String {
        if let originalStart {
            return "\(activity.id.uuidString)@\(Int(originalStart.timeIntervalSince1970))"
        }
        return activity.id.uuidString
    }

    public init(activity: Activity, originalStart: Date?, start: Date?, end: Date?, isRescheduledException: Bool) {
        self.activity = activity
        self.originalStart = originalStart
        self.start = start
        self.end = end
        self.isRescheduledException = isRescheduledException
    }

    /// The span used for overlap checks. An event with no end occupies only its start instant.
    public var busyInterval: DateInterval? {
        guard let start else { return nil }
        return DateInterval(start: start, end: max(start, end ?? start))
    }
}
