import Foundation

/// The kinds of items ABBO manages (spec §15).
public enum ActivityKind: String, Codable, Sendable, CaseIterable {
    /// Has a start time and optionally an end time.
    case event
    /// Something to do, with or without a time.
    case task
    /// A date by which something must be done. Distinct from the time reserved to do it.
    case deadline
    /// A scheduled alert at a moment.
    case reminder
    /// A persistent wake-up alert (AlarmKit on iPhone, where supported).
    case alarm
    /// Covers one or more whole days.
    case allDayEvent

    /// Whether this kind occupies time on the grid and therefore takes part in overlap checks.
    public var occupiesTime: Bool {
        self == .event
    }

    /// Whether this kind can appear in the Overdue Tasks section.
    public var canBeOverdue: Bool {
        self == .task || self == .deadline
    }
}

public enum ActivityStatus: String, Codable, Sendable {
    case scheduled
    case completed
    case cancelled
}

/// Where an activity came from (spec §16 "Provenienza").
public enum ActivitySource: String, Codable, Sendable {
    case manual
    case assistant
    case canvas
    case fileImport
    case sync
}

/// How an activity's clock time behaves when the user changes time zone (spec §64).
public enum TimeAnchor: String, Codable, Sendable {
    /// Bound to a precise instant in a specific zone. A 09:00 class in New Orleans stays 09:00 New Orleans time.
    case fixedZone
    /// Bound to local wall-clock time wherever the user is, such as a personal alarm at 07:00.
    case floating
}

/// A calendar day without a time, used for untimed tasks and all-day events.
public struct LocalDate: Codable, Hashable, Comparable, Sendable, CustomStringConvertible {
    public var year: Int
    public var month: Int
    public var day: Int

    public init(year: Int, month: Int, day: Int) {
        self.year = year
        self.month = month
        self.day = day
    }

    public init(_ date: Date, in timeZone: TimeZone) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        self.init(year: parts.year!, month: parts.month!, day: parts.day!)
    }

    /// The instant this day starts in the given zone.
    public func startOfDay(in timeZone: TimeZone) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return calendar.date(from: DateComponents(year: year, month: month, day: day))!
    }

    public func adding(days: Int) -> LocalDate {
        let utc = TimeZone(identifier: "UTC")!
        let shifted = startOfDay(in: utc).addingTimeInterval(TimeInterval(days) * 86_400)
        return LocalDate(shifted, in: utc)
    }

    public static func < (lhs: LocalDate, rhs: LocalDate) -> Bool {
        (lhs.year, lhs.month, lhs.day) < (rhs.year, rhs.month, rhs.day)
    }

    public var description: String {
        String(format: "%04d-%02d-%02d", year, month, day)
    }
}

/// A single calendar item: event, task, deadline, reminder, alarm or all-day event (spec §16).
public struct Activity: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var title: String
    public var kind: ActivityKind

    /// Start instant for timed items.
    public var start: Date?
    /// End instant. `nil` means the end is unspecified; ABBO never invents a duration (spec §30).
    public var end: Date?
    /// Day for untimed tasks and the first day of all-day events.
    public var day: LocalDate?
    /// Last day (inclusive) of a multi-day all-day event.
    public var endDay: LocalDate?
    /// Due instant for tasks and deadlines. Separate from `start`, which is when work is planned (spec §15).
    public var dueDate: Date?

    public var timeZoneID: String
    public var anchor: TimeAnchor

    public var categoryID: UUID?
    public var details: String?
    public var location: String?
    public var notes: String?

    public var recurrence: RecurrenceRule?
    public var exceptions: [RecurrenceException]

    /// Per-activity alert settings. `nil` inherits from the category, then from general preferences (spec §39).
    public var alerts: AlertOverride?

    public var attachmentIDs: [UUID]
    public var status: ActivityStatus
    public var completedAt: Date?

    public var source: ActivitySource
    public var externalID: String?
    /// For an alarm or reminder tied to an event, such as a 05:50 wake-up for a 06:00 van (spec §40).
    public var linkedActivityID: UUID?

    public var createdAt: Date
    public var updatedAt: Date
    /// Incremented on every saved change. Used to detect stale undo and sync conflicts.
    public var version: Int
    /// Soft-delete marker, kept so sync and undo never resurrect or lose items (spec §70).
    public var deletedAt: Date?

    public init(
        id: UUID = UUID(),
        title: String,
        kind: ActivityKind,
        start: Date? = nil,
        end: Date? = nil,
        day: LocalDate? = nil,
        endDay: LocalDate? = nil,
        dueDate: Date? = nil,
        timeZoneID: String = TimeZone.current.identifier,
        anchor: TimeAnchor = .fixedZone,
        categoryID: UUID? = nil,
        details: String? = nil,
        location: String? = nil,
        notes: String? = nil,
        recurrence: RecurrenceRule? = nil,
        exceptions: [RecurrenceException] = [],
        alerts: AlertOverride? = nil,
        attachmentIDs: [UUID] = [],
        status: ActivityStatus = .scheduled,
        completedAt: Date? = nil,
        source: ActivitySource = .manual,
        externalID: String? = nil,
        linkedActivityID: UUID? = nil,
        createdAt: Date = Date(),
        updatedAt: Date = Date(),
        version: Int = 1,
        deletedAt: Date? = nil
    ) {
        self.id = id
        self.title = title
        self.kind = kind
        self.start = start
        self.end = end
        self.day = day
        self.endDay = endDay
        self.dueDate = dueDate
        self.timeZoneID = timeZoneID
        self.anchor = anchor
        self.categoryID = categoryID
        self.details = details
        self.location = location
        self.notes = notes
        self.recurrence = recurrence
        self.exceptions = exceptions
        self.alerts = alerts
        self.attachmentIDs = attachmentIDs
        self.status = status
        self.completedAt = completedAt
        self.source = source
        self.externalID = externalID
        self.linkedActivityID = linkedActivityID
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.version = version
        self.deletedAt = deletedAt
    }

    public var timeZone: TimeZone {
        TimeZone(identifier: timeZoneID) ?? .current
    }

    /// Planned duration, if both ends are known.
    public var duration: TimeInterval? {
        guard let start, let end else { return nil }
        return end.timeIntervalSince(start)
    }

    public var isDeleted: Bool { deletedAt != nil }
    public var isTimed: Bool { start != nil }
    public var isRecurring: Bool { recurrence != nil }
}
