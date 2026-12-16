import Foundation

/// Which categories a view shows (spec §22). Filters never copy or hide data from the engine.
public struct CategoryFilter: Hashable, Sendable {
    /// Empty means "all categories".
    public var categoryIDs: Set<UUID>
    public var includeUncategorized: Bool

    public init(categoryIDs: Set<UUID> = [], includeUncategorized: Bool = true) {
        self.categoryIDs = categoryIDs
        self.includeUncategorized = includeUncategorized
    }

    public static let all = CategoryFilter()

    public var isActive: Bool { !categoryIDs.isEmpty }

    public func allows(_ activity: Activity) -> Bool {
        guard isActive else { return true }
        guard let category = activity.categoryID else { return includeUncategorized }
        return categoryIDs.contains(category)
    }
}

/// A summary of one period (spec §56, §57). Scheduled time is never presented as time actually spent.
public struct StatisticsReport: Codable, Hashable, Sendable {
    public var periodStart: Date
    public var periodEnd: Date
    public var activityCount: Int
    /// Union of busy time, so overlapping events are not counted twice.
    public var scheduledHours: Double
    /// Keyed by category id string, or "none" for uncategorised.
    public var hoursByCategory: [String: Double]
    public var sessionsByCategory: [String: Int]
    public var tasksCompleted: Int
    public var tasksOpen: Int
    public var tasksOverdue: Int
    public var deadlinesMet: Int
    public var deadlinesMissed: Int
    public var cancelledCount: Int
    public var rescheduledCount: Int
    public var freeHours: Double

    public static let uncategorizedKey = "none"
}

public struct GoalProgress: Hashable, Sendable {
    public var goal: Goal
    public var value: Double
    public var fraction: Double { goal.target > 0 ? min(1, value / goal.target) : 0 }
}

public enum StatisticsCalculator {
    public static func period(_ period: GoalPeriod, containing date: Date, timeZone: TimeZone, firstWeekday: Int) -> DateInterval {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        calendar.firstWeekday = firstWeekday
        let component: Calendar.Component = switch period {
        case .week: .weekOfYear
        case .month: .month
        case .year: .year
        }
        return calendar.dateInterval(of: component, for: date)!
    }

    public static func report(
        activities: [Activity],
        history: [HistoryEntry],
        period: DateInterval,
        now: Date,
        timeZone: TimeZone
    ) -> StatisticsReport {
        let live = activities.filter { !$0.isDeleted }
        let occurrences = live.flatMap { RecurrenceExpander.occurrences(of: $0, in: period, currentTimeZone: timeZone) }
        let timed = occurrences.filter { $0.activity.kind.occupiesTime && $0.activity.status != .cancelled }
        let clipped = timed.compactMap { $0.busyInterval?.intersection(with: period) }.filter { $0.duration > 0 }
        let busy = SlotFinder.merge(clipped).reduce(0) { $0 + $1.duration }

        var hoursByCategory: [String: Double] = [:]
        var sessionsByCategory: [String: Int] = [:]
        let byCategory = Dictionary(grouping: timed) { $0.activity.categoryID?.uuidString ?? StatisticsReport.uncategorizedKey }
        for (key, items) in byCategory {
            let spans = SlotFinder.merge(items.compactMap { $0.busyInterval?.intersection(with: period) }.filter { $0.duration > 0 })
            hoursByCategory[key] = spans.reduce(0) { $0 + $1.duration } / 3600
            sessionsByCategory[key] = items.count
        }

        let tasks = live.filter { $0.kind.canBeOverdue }.filter { task in
            let reference = task.dueDate ?? task.start ?? task.day?.startOfDay(in: timeZone)
            return reference.map { period.contains($0) } ?? false
        }
        let overdue = OverdueClassifier.overdue(tasks, now: now, timeZone: timeZone)
        let deadlines = tasks.filter { $0.dueDate != nil }
        let met = deadlines.filter { task in
            guard task.status == .completed, let done = task.completedAt, let due = task.dueDate else { return false }
            return done <= due
        }.count
        let missed = deadlines.filter { task in
            guard let due = task.dueDate, due < now else { return false }
            if task.status == .completed, let done = task.completedAt { return done > due }
            return task.status == .scheduled
        }.count

        let inPeriod = history.filter { period.contains($0.timestamp) && $0.undoneBy == nil }
        let cancelled = inPeriod.filter { $0.action == .deleted || $0.action == .occurrenceCancelled }.count
        let rescheduled = inPeriod.filter { $0.action == .moved || $0.action == .occurrenceRescheduled }.count

        return StatisticsReport(
            periodStart: period.start,
            periodEnd: period.end,
            activityCount: occurrences.count,
            scheduledHours: busy / 3600,
            hoursByCategory: hoursByCategory,
            sessionsByCategory: sessionsByCategory,
            tasksCompleted: tasks.filter { $0.status == .completed }.count,
            tasksOpen: tasks.filter { $0.status == .scheduled }.count,
            tasksOverdue: overdue.count,
            deadlinesMet: met,
            deadlinesMissed: missed,
            cancelledCount: cancelled,
            rescheduledCount: rescheduled,
            freeHours: max(0, period.duration - busy) / 3600
        )
    }

    /// Progress toward a goal in the period. Never changes the calendar (spec §58).
    public static func progress(of goal: Goal, activities: [Activity], period: DateInterval, timeZone: TimeZone) -> GoalProgress {
        let matching = activities.filter { !$0.isDeleted && (goal.categoryIDs.isEmpty || goal.categoryIDs.contains($0.categoryID ?? UUID())) }
        let occurrences = matching.flatMap { RecurrenceExpander.occurrences(of: $0, in: period, currentTimeZone: timeZone) }
        let counted: [Occurrence]
        switch goal.measure {
        case .scheduled:
            counted = occurrences.filter { $0.activity.status != .cancelled && $0.start != nil }
        case .completed:
            counted = occurrences.filter { $0.activity.status == .completed }
        }
        let value: Double
        switch goal.unit {
        case .sessions:
            value = Double(counted.count)
        case .hours:
            let spans = SlotFinder.merge(counted.compactMap { $0.busyInterval?.intersection(with: period) }.filter { $0.duration > 0 })
            value = spans.reduce(0) { $0 + $1.duration } / 3600
        }
        return GoalProgress(goal: goal, value: value)
    }
}

/// Global search across activities, messages, files and history (spec §55).
public enum SearchScope: String, CaseIterable, Sendable {
    case all, activities, chat, files, changes
}

public enum SearchResult: Hashable, Sendable, Identifiable {
    case activity(Activity)
    case message(Message)
    case file(Attachment)
    case change(HistoryEntry)

    public var id: String {
        switch self {
        case .activity(let a): return "a-\(a.id)"
        case .message(let m): return "m-\(m.id)"
        case .file(let f): return "f-\(f.id)"
        case .change(let h): return "h-\(h.id)"
        }
    }

    public var date: Date {
        switch self {
        case .activity(let a): return a.start ?? a.dueDate ?? a.updatedAt
        case .message(let m): return m.createdAt
        case .file(let f): return f.createdAt
        case .change(let h): return h.timestamp
        }
    }
}

public enum SearchEngine {
    public static func search(
        _ query: String,
        scope: SearchScope = .all,
        categoryID: UUID? = nil,
        dateRange: DateInterval? = nil,
        activities: [Activity],
        messages: [Message],
        files: [Attachment],
        history: [HistoryEntry],
        categories: [ActivityCategory]
    ) -> [SearchResult] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return [] }
        func hit(_ text: String?) -> Bool {
            guard let text else { return false }
            return text.range(of: needle, options: [.caseInsensitive, .diacriticInsensitive]) != nil
        }
        let matchingCategoryIDs = Set(categories.filter { hit($0.name) }.map(\.id))
        var results: [SearchResult] = []

        if scope == .all || scope == .activities {
            results += activities.filter { activity in
                !activity.isDeleted
                    && (categoryID == nil || activity.categoryID == categoryID)
                    && (hit(activity.title) || hit(activity.notes) || hit(activity.details) || hit(activity.location)
                        || activity.categoryID.map(matchingCategoryIDs.contains) == true)
            }.map(SearchResult.activity)
        }
        if (scope == .all || scope == .chat) && categoryID == nil {
            results += messages.filter { $0.deletedAt == nil && hit($0.text) }.map(SearchResult.message)
        }
        if (scope == .all || scope == .files) && categoryID == nil {
            results += files.filter { $0.deletedAt == nil && (hit($0.fileName) || hit($0.extractedText)) }.map(SearchResult.file)
        }
        if scope == .all || scope == .changes {
            results += history.filter { entry in
                (categoryID == nil || (entry.after ?? entry.before)?.categoryID == categoryID)
                    && (hit(entry.after?.title) || hit(entry.before?.title))
            }.map(SearchResult.change)
        }
        if let dateRange {
            results = results.filter { dateRange.contains($0.date) }
        }
        return results.sorted { $0.date > $1.date }
    }
}
