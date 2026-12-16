import Foundation

/// An overlap between a proposed time and an existing occurrence (spec §32).
public struct Conflict: Hashable, Sendable {
    /// The item being created or changed.
    public var subjectID: UUID
    public var subjectInterval: DateInterval
    /// The existing occurrence it overlaps. ActivityCategory filters never hide it (spec §22).
    public var existing: Occurrence
}

public enum ConflictChecker {
    /// Two spans overlap when they share time. A zero-length span (an event with no end)
    /// overlaps another span only if it starts strictly inside it.
    public static func overlaps(_ a: DateInterval, _ b: DateInterval) -> Bool {
        switch (a.duration == 0, b.duration == 0) {
        case (true, true): return a.start == b.start
        case (true, false): return a.start >= b.start && a.start < b.end
        case (false, true): return b.start >= a.start && b.start < a.end
        case (false, false): return a.start < b.end && b.start < a.end
        }
    }

    /// Conflicts between `subject`'s occurrences in `window` and every other time-occupying item.
    static func conflicts(
        for subject: Activity,
        among others: [Activity],
        window: DateInterval,
        currentTimeZone: TimeZone
    ) -> [Conflict] {
        guard subject.kind.occupiesTime, !subject.isDeleted, subject.status != .cancelled else { return [] }
        let subjectOccurrences = RecurrenceExpander.occurrences(of: subject, in: window, currentTimeZone: currentTimeZone)
        guard !subjectOccurrences.isEmpty else { return [] }

        var result: [Conflict] = []
        for other in others where other.id != subject.id && other.kind.occupiesTime && other.status != .cancelled {
            let otherOccurrences = RecurrenceExpander.occurrences(of: other, in: window, currentTimeZone: currentTimeZone)
            for mine in subjectOccurrences {
                guard let mineSpan = mine.busyInterval else { continue }
                for theirs in otherOccurrences {
                    guard let theirSpan = theirs.busyInterval else { continue }
                    if overlaps(mineSpan, theirSpan) {
                        result.append(Conflict(subjectID: subject.id, subjectInterval: mineSpan, existing: theirs))
                    }
                }
            }
        }
        return result
    }
}

/// Finds free time (spec §33). Never books anything.
public enum SlotFinder {
    /// Free gaps inside `window` that can hold `duration`, after removing busy spans and
    /// keeping only the parts inside `allowedSpans` when given (opening hours, "afternoon").
    public static func freeGaps(
        in window: DateInterval,
        duration: TimeInterval,
        busy: [DateInterval],
        allowedSpans: [DateInterval]? = nil
    ) -> [DateInterval] {
        let allowed = (allowedSpans ?? [window]).compactMap { $0.intersection(with: window) }.filter { $0.duration > 0 }
        let merged = merge(busy.filter { $0.duration > 0 })
        var gaps: [DateInterval] = []
        for span in allowed.sorted(by: { $0.start < $1.start }) {
            var cursor = span.start
            for block in merged where block.end > span.start && block.start < span.end {
                if block.start > cursor {
                    gaps.append(DateInterval(start: cursor, end: block.start))
                }
                cursor = max(cursor, block.end)
            }
            if cursor < span.end {
                gaps.append(DateInterval(start: cursor, end: span.end))
            }
        }
        return gaps.filter { $0.duration >= duration }
    }

    static func merge(_ spans: [DateInterval]) -> [DateInterval] {
        var result: [DateInterval] = []
        for span in spans.sorted(by: { $0.start < $1.start }) {
            if let last = result.last, span.start <= last.end {
                result[result.count - 1] = DateInterval(start: last.start, end: max(last.end, span.end))
            } else {
                result.append(span)
            }
        }
        return result
    }
}

/// Classification of a task that was not completed on time (spec §37).
public enum OverdueReason: String, Sendable {
    /// Planned for an earlier day and not done; the real deadline has not passed (or there is none).
    case notDoneOnPlannedDay
    /// The due date itself has passed.
    case pastDeadline
}

public struct OverdueTask: Hashable, Sendable {
    public var activity: Activity
    public var reason: OverdueReason
}

public enum OverdueClassifier {
    /// Tasks keep their original date; this only reports them (spec §37). Events never become overdue.
    public static func overdue(_ activities: [Activity], now: Date, timeZone: TimeZone) -> [OverdueTask] {
        let today = LocalDate(now, in: timeZone)
        return activities.compactMap { activity in
            guard activity.kind.canBeOverdue, !activity.isDeleted, activity.status == .scheduled else { return nil }
            if let due = activity.dueDate, due < now {
                return OverdueTask(activity: activity, reason: .pastDeadline)
            }
            let plannedDay = activity.day ?? activity.start.map { LocalDate($0, in: activity.timeZone) }
            if let plannedDay, plannedDay < today {
                return OverdueTask(activity: activity, reason: .notDoneOnPlannedDay)
            }
            return nil
        }
    }
}

/// A local notification or alarm that should be scheduled with the OS.
public struct PlannedAlert: Hashable, Sendable {
    /// Deterministic, so rescheduling replaces rather than duplicates (spec §72 "Notifica dopo spostamento").
    public var identifier: String
    public var activityID: UUID
    public var fireDate: Date
    public var mode: AlertMode
    public var title: String
    public var occurrenceStart: Date?
}

public enum NotificationPlanner {
    /// Resolves alert rules with the priority activity > category > general (spec §39).
    public static func rules(for activity: Activity, category: ActivityCategory?, preferences: UserPreferences) -> [AlertRule] {
        if let own = activity.alerts { return own.rules }
        if let categoryRules = category?.alerts { return categoryRules.rules }
        return preferences.defaultAlerts
    }

    /// Plans the next alerts from `now` up to `horizon`, limited to `limit` items because iOS keeps
    /// at most 64 pending local notifications per app. The app refills this window regularly.
    public static func plan(
        activities: [Activity],
        categories: [UUID: ActivityCategory],
        preferences: UserPreferences,
        now: Date,
        horizon: TimeInterval = 14 * 86_400,
        limit: Int = 64
    ) -> [PlannedAlert] {
        let window = DateInterval(start: now, duration: horizon)
        let expansionWindow = DateInterval(start: now.addingTimeInterval(-86_400), end: window.end.addingTimeInterval(86_400))
        var alerts: [PlannedAlert] = []

        for activity in activities where !activity.isDeleted && activity.status == .scheduled {
            let category = activity.categoryID.flatMap { categories[$0] }
            let rules = rules(for: activity, category: category, preferences: preferences).filter { $0.mode != .disabled }
            guard !rules.isEmpty else { continue }

            let occurrences = RecurrenceExpander.occurrences(of: activity, in: expansionWindow, currentTimeZone: preferences.timeZone)
            for occurrence in occurrences {
                let anchor = occurrence.start ?? activity.dueDate
                for rule in rules {
                    let fire: Date?
                    switch rule.trigger {
                    case .minutesBefore(let minutes): fire = anchor.map { $0.addingTimeInterval(TimeInterval(-60 * minutes)) }
                    case .at(let date): fire = date
                    }
                    guard let fire, window.contains(fire) else { continue }
                    let occurrenceKey = occurrence.originalStart.map { String(Int($0.timeIntervalSince1970)) } ?? "single"
                    alerts.append(PlannedAlert(
                        identifier: "abbo.\(activity.id.uuidString).\(occurrenceKey).\(rule.key)",
                        activityID: activity.id,
                        fireDate: fire,
                        mode: rule.mode,
                        title: activity.title,
                        occurrenceStart: occurrence.originalStart
                    ))
                }
            }
        }
        let unique = Dictionary(alerts.map { ($0.identifier, $0) }, uniquingKeysWith: { first, _ in first }).values
        return unique.sorted { ($0.fireDate, $0.identifier) < ($1.fireDate, $1.identifier) }.prefix(limit).map { $0 }
    }
}
