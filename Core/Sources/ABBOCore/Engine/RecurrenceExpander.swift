import Foundation

/// Turns activities into concrete occurrences inside a window (spec §34, §35, §64).
public enum RecurrenceExpander {
    /// Hard cap so a malformed rule can never hang the app.
    static let maxIterations = 20_000

    /// Occurrences of `activity` whose busy span touches `window`, in the user's current zone.
    /// Untimed tasks and all-day items are returned when their day falls inside the window.
    public static func occurrences(
        of activity: Activity,
        in window: DateInterval,
        currentTimeZone: TimeZone
    ) -> [Occurrence] {
        guard !activity.isDeleted else { return [] }

        guard let rawStart = activity.start else {
            return untimedOccurrences(of: activity, in: window, currentTimeZone: currentTimeZone)
        }

        guard let rule = activity.recurrence else {
            let start = TimeResolver.effectiveInstant(rawStart, of: activity, currentTimeZone: currentTimeZone)
            let end = activity.end.map { TimeResolver.effectiveInstant($0, of: activity, currentTimeZone: currentTimeZone) }
            let occurrence = Occurrence(activity: activity, originalStart: rawStart, start: start, end: end, isRescheduledException: false)
            return intersects(occurrence, window) ? [occurrence] : []
        }

        return expand(activity, rule: rule, seriesStart: rawStart, window: window, currentTimeZone: currentTimeZone)
    }

    private static func untimedOccurrences(of activity: Activity, in window: DateInterval, currentTimeZone: TimeZone) -> [Occurrence] {
        guard let day = activity.day else { return [] }
        let lastDay = activity.endDay ?? day
        let dayStart = day.startOfDay(in: currentTimeZone)
        let dayEnd = lastDay.adding(days: 1).startOfDay(in: currentTimeZone)
        guard dayEnd > window.start, dayStart < window.end else { return [] }
        return [Occurrence(activity: activity, originalStart: nil, start: nil, end: nil, isRescheduledException: false)]
    }

    private static func intersects(_ occurrence: Occurrence, _ window: DateInterval) -> Bool {
        guard let busy = occurrence.busyInterval else { return false }
        if busy.duration == 0 {
            return busy.start >= window.start && busy.start < window.end
        }
        return busy.end > window.start && busy.start < window.end
    }

    private static func expand(
        _ activity: Activity,
        rule: RecurrenceRule,
        seriesStart: Date,
        window: DateInterval,
        currentTimeZone: TimeZone
    ) -> [Occurrence] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = activity.timeZone
        calendar.firstWeekday = 2

        let startParts = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second, .weekday], from: seriesStart)
        let duration = activity.duration
        let weekdays = rule.weekdays.isEmpty ? [startParts.weekday!] : rule.weekdays
        let firstDay = calendar.startOfDay(for: seriesStart)
        let firstWeek = calendar.dateInterval(of: .weekOfYear, for: seriesStart)!.start

        var results: [Occurrence] = []
        var produced = 0
        var dayCursor = firstDay

        // Rescheduled exceptions can move an occurrence into the window from outside, so check those separately.
        let exceptionsByStart = Dictionary(activity.exceptions.map { ($0.originalStart, $0) }, uniquingKeysWith: { _, last in last })

        for _ in 0..<maxIterations {
            if let until = rule.until, dayCursor > until { break }
            if let count = rule.count, produced >= count { break }
            // Stop once past the window; rescheduled occurrences can be at most a year away from their slot.
            if dayCursor > window.end.addingTimeInterval(366 * 86_400) { break }

            if matches(dayCursor, rule: rule, weekdays: weekdays, calendar: calendar, firstDay: firstDay, firstWeek: firstWeek, startParts: startParts),
               let original = calendar.date(bySettingHour: startParts.hour!, minute: startParts.minute!, second: startParts.second!, of: dayCursor),
               original >= seriesStart {
                if let until = rule.until, original > until { break }
                produced += 1

                let paused = rule.pauses.contains { $0.interval.contains(original) }
                if !paused {
                    var start = original
                    var end = duration.map { original.addingTimeInterval($0) }
                    var rescheduled = false
                    var cancelled = false
                    if let exception = exceptionsByStart[original] {
                        switch exception.change {
                        case .cancelled:
                            cancelled = true
                        case .rescheduled(let newStart, let newEnd):
                            start = newStart
                            end = newEnd
                            rescheduled = true
                        }
                    }
                    if !cancelled {
                        let effectiveStart = TimeResolver.effectiveInstant(start, of: activity, currentTimeZone: currentTimeZone)
                        let effectiveEnd = end.map { TimeResolver.effectiveInstant($0, of: activity, currentTimeZone: currentTimeZone) }
                        let occurrence = Occurrence(
                            activity: activity,
                            originalStart: original,
                            start: effectiveStart,
                            end: effectiveEnd,
                            isRescheduledException: rescheduled
                        )
                        if intersects(occurrence, window) { results.append(occurrence) }
                    }
                }
            }
            guard let next = calendar.date(byAdding: .day, value: 1, to: dayCursor) else { break }
            dayCursor = next
        }
        return results.sorted { ($0.start ?? .distantPast) < ($1.start ?? .distantPast) }
    }

    private static func matches(
        _ day: Date,
        rule: RecurrenceRule,
        weekdays: Set<Int>,
        calendar: Calendar,
        firstDay: Date,
        firstWeek: Date,
        startParts: DateComponents
    ) -> Bool {
        let parts = calendar.dateComponents([.year, .month, .day, .weekday], from: day)
        switch rule.frequency {
        case .daily:
            let days = calendar.dateComponents([.day], from: firstDay, to: day).day ?? 0
            return days % rule.interval == 0
        case .weekly:
            guard weekdays.contains(parts.weekday!) else { return false }
            let week = calendar.dateInterval(of: .weekOfYear, for: day)!.start
            let weeks = (calendar.dateComponents([.day], from: firstWeek, to: week).day ?? 0) / 7
            return weeks % rule.interval == 0
        case .monthly:
            if let ordinal = rule.weekdayOrdinal {
                guard weekdays.contains(parts.weekday!), RecurrenceRule.isOrdinal(ordinal, day, calendar: calendar) else { return false }
            } else {
                guard parts.day == startParts.day else { return false }
            }
            let months = (parts.year! - startParts.year!) * 12 + (parts.month! - startParts.month!)
            return months % rule.interval == 0
        case .yearly:
            guard parts.day == startParts.day, parts.month == startParts.month else { return false }
            return (parts.year! - startParts.year!) % rule.interval == 0
        }
    }
}

/// Applies the time-anchor rules of spec §64.
public enum TimeResolver {
    /// For fixed-zone items the stored instant is returned unchanged.
    /// For floating items, the wall-clock time in the item's original zone is re-applied in the user's current zone.
    public static func effectiveInstant(_ instant: Date, of activity: Activity, currentTimeZone: TimeZone) -> Date {
        guard activity.anchor == .floating, activity.timeZone.identifier != currentTimeZone.identifier else {
            return instant
        }
        var source = Calendar(identifier: .gregorian)
        source.timeZone = activity.timeZone
        let wallClock = source.dateComponents([.year, .month, .day, .hour, .minute, .second], from: instant)
        var target = Calendar(identifier: .gregorian)
        target.timeZone = currentTimeZone
        return target.date(from: wallClock) ?? instant
    }
}
