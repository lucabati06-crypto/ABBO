import Foundation

/// What a completed operation did. Stored per request so a repeated request returns the same receipt.
public struct OperationReceipt: Codable, Hashable, Sendable {
    public var batchID: UUID
    public var historyEntryIDs: [UUID]
    /// The saved state of every activity the operation touched.
    public var activities: [Activity]
}

public enum ValidationIssue: Hashable, Sendable {
    case emptyTitle
    case missingStart
    case endBeforeStart
    case missingDay
    case unknownCategory(UUID)
    case invalidRecurrence(String)
    case notATask
}

/// The honest result of an operation (spec §67). Only `.completed` means something was saved.
public enum OperationOutcome: Hashable, Sendable {
    /// Saved and verified by reading it back.
    case completed(OperationReceipt)
    /// The same request was already processed; nothing was done again.
    case alreadyApplied(OperationReceipt)
    /// Nothing needed changing, such as cancelling an occurrence that is already cancelled (spec §45).
    case noChangeNeeded(reason: String, existingEntry: HistoryEntry?)
    /// Overlaps found; nothing was changed. Retry with `allowOverlaps` once the user agrees (spec §32).
    case conflicts([Conflict])
    case invalid(ValidationIssue)
    case notFound(UUID)
    /// Undo would overwrite a later change; nothing was changed (spec §53).
    case stale(current: Activity)
    /// The write failed and nothing was saved.
    case failed(String)

    public var receipt: OperationReceipt? {
        switch self {
        case .completed(let receipt), .alreadyApplied(let receipt): return receipt
        default: return nil
        }
    }

    public var isCompleted: Bool {
        if case .completed = self { return true }
        return false
    }
}

/// The single place where calendar data changes (spec §28, §69). Both chat and manual edits go through it.
@MainActor
public final class CalendarEngine {
    public let store: CalendarStore
    private let now: () -> Date

    /// How far ahead recurring items are checked for overlaps.
    public var conflictHorizon: TimeInterval = 366 * 86_400

    public init(store: CalendarStore, now: @escaping () -> Date = Date.init) {
        self.store = store
        self.now = now
    }

    public var preferences: UserPreferences { store.preferences() }
    private var currentTimeZone: TimeZone { preferences.timeZone }

    // MARK: - Queries

    /// Every occurrence in the window, regardless of category filters. Views filter afterwards.
    public func occurrences(in window: DateInterval) -> [Occurrence] {
        store.activities(includeDeleted: false)
            .flatMap { RecurrenceExpander.occurrences(of: $0, in: window, currentTimeZone: currentTimeZone) }
            .sorted { ($0.start ?? .distantPast, $0.activity.title) < ($1.start ?? .distantPast, $1.activity.title) }
    }

    /// Overlaps a proposed activity would create, checked against the whole calendar.
    public func conflicts(for proposed: Activity) -> [Conflict] {
        conflicts(for: [proposed], against: store.activities(includeDeleted: false))
    }

    public func freeSlots(in window: DateInterval, duration: TimeInterval, allowedSpans: [DateInterval]? = nil) -> [DateInterval] {
        let busy = occurrences(in: window)
            .filter { $0.activity.kind.occupiesTime && $0.activity.status != .cancelled }
            .compactMap(\.busyInterval)
        return SlotFinder.freeGaps(in: window, duration: duration, busy: busy, allowedSpans: allowedSpans)
    }

    public func overdueTasks() -> [OverdueTask] {
        OverdueClassifier.overdue(store.activities(includeDeleted: false), now: now(), timeZone: currentTimeZone)
    }

    public func plannedAlerts(limit: Int = 64) -> [PlannedAlert] {
        let categories = Dictionary(store.categories(includeDeleted: false).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        return NotificationPlanner.plan(
            activities: store.activities(includeDeleted: false),
            categories: categories,
            preferences: preferences,
            now: now(),
            limit: limit
        )
    }

    // MARK: - Activity operations

    public func create(
        _ activity: Activity,
        actor: ChangeActor,
        requestID: UUID? = nil,
        allowOverlaps: Bool = false
    ) -> OperationOutcome {
        var new = activity
        new.version = 1
        new.createdAt = now()
        new.deletedAt = nil
        return apply([Change(action: .created, before: nil, after: new)], actor: actor, requestID: requestID, allowOverlaps: allowOverlaps)
    }

    /// Edits an activity in place, keeping its identity (spec §31).
    public func update(
        _ id: UUID,
        actor: ChangeActor,
        requestID: UUID? = nil,
        allowOverlaps: Bool = false,
        _ mutate: (inout Activity) -> Void
    ) -> OperationOutcome {
        if let done = processed(requestID) { return done }
        guard let current = store.activity(id: id), !current.isDeleted else { return .notFound(id) }
        var changed = current
        mutate(&changed)
        changed.id = current.id
        changed.createdAt = current.createdAt
        let timeChanged = changed.start != current.start || changed.end != current.end || changed.day != current.day
        var withoutTimes = changed
        withoutTimes.start = current.start
        withoutTimes.end = current.end
        withoutTimes.day = current.day
        let action: HistoryAction = timeChanged && withoutTimes == current ? .moved : .updated
        return apply([Change(action: action, before: current, after: changed)], actor: actor, requestID: requestID, allowOverlaps: allowOverlaps)
    }

    /// Moves an activity to a new start, keeping its duration unless a new end is given (spec §31).
    public func move(
        _ id: UUID,
        toStart newStart: Date,
        newEnd: Date?? = nil,
        actor: ChangeActor,
        requestID: UUID? = nil,
        allowOverlaps: Bool = false
    ) -> OperationOutcome {
        update(id, actor: actor, requestID: requestID, allowOverlaps: allowOverlaps) { activity in
            let duration = activity.duration
            activity.start = newStart
            if let explicitEnd = newEnd {
                activity.end = explicitEnd
            } else {
                activity.end = duration.map { newStart.addingTimeInterval($0) }
            }
            activity.day = nil
        }
    }

    /// Soft-deletes an activity so sync, undo and history stay consistent.
    public func delete(_ id: UUID, actor: ChangeActor, requestID: UUID? = nil) -> OperationOutcome {
        if let done = processed(requestID) { return done }
        guard let current = store.activity(id: id) else { return .notFound(id) }
        guard !current.isDeleted else {
            return .noChangeNeeded(reason: "Already deleted", existingEntry: lastEntry(for: id, action: .deleted))
        }
        var deleted = current
        deleted.deletedAt = now()
        return apply([Change(action: .deleted, before: current, after: deleted)], actor: actor, requestID: requestID, allowOverlaps: true)
    }

    public func duplicate(
        _ id: UUID,
        toStart newStart: Date? = nil,
        actor: ChangeActor,
        requestID: UUID? = nil,
        allowOverlaps: Bool = false
    ) -> OperationOutcome {
        if let done = processed(requestID) { return done }
        guard let original = store.activity(id: id), !original.isDeleted else { return .notFound(id) }
        var copy = original
        copy.id = UUID()
        copy.externalID = nil
        copy.status = .scheduled
        copy.completedAt = nil
        if let newStart {
            let duration = original.duration
            copy.start = newStart
            copy.end = duration.map { newStart.addingTimeInterval($0) }
        }
        return create(copy, actor: actor, requestID: requestID, allowOverlaps: allowOverlaps)
    }

    public func setCompleted(_ id: UUID, _ completed: Bool, actor: ChangeActor, requestID: UUID? = nil) -> OperationOutcome {
        if let done = processed(requestID) { return done }
        guard let current = store.activity(id: id), !current.isDeleted else { return .notFound(id) }
        guard current.kind.canBeOverdue else { return .invalid(.notATask) }
        let target: ActivityStatus = completed ? .completed : .scheduled
        guard current.status != target else {
            return .noChangeNeeded(reason: completed ? "Already completed" : "Already open", existingEntry: nil)
        }
        var changed = current
        changed.status = target
        changed.completedAt = completed ? now() : nil
        return apply([Change(action: completed ? .completed : .reopened, before: current, after: changed)],
                     actor: actor, requestID: requestID, allowOverlaps: true)
    }

    // MARK: - Recurring series

    /// Removes one occurrence and keeps the rest of the series (spec §35).
    /// If it is already removed, reports that instead of acting again (spec §45).
    public func cancelOccurrence(
        seriesID: UUID,
        originalStart: Date,
        reason: String? = nil,
        actor: ChangeActor,
        requestID: UUID? = nil
    ) -> OperationOutcome {
        if let done = processed(requestID) { return done }
        guard let series = store.activity(id: seriesID), !series.isDeleted else { return .notFound(seriesID) }
        guard series.recurrence != nil else { return .invalid(.invalidRecurrence("Not a recurring activity")) }
        if let existing = series.exceptions.first(where: { $0.originalStart == originalStart }), existing.change == .cancelled {
            let entry = store.history().last { $0.activityID == seriesID && $0.action == .occurrenceCancelled && $0.occurrenceStart == originalStart && $0.undoneBy == nil }
            return .noChangeNeeded(reason: "Occurrence already cancelled", existingEntry: entry)
        }
        var changed = series
        changed.exceptions.removeAll { $0.originalStart == originalStart }
        changed.exceptions.append(RecurrenceException(originalStart: originalStart, change: .cancelled, reason: reason, recordedAt: now(), source: actor.source))
        return apply([Change(action: .occurrenceCancelled, before: series, after: changed, occurrenceStart: originalStart)],
                     actor: actor, requestID: requestID, allowOverlaps: true)
    }

    /// Moves one occurrence of a series without touching the others.
    public func rescheduleOccurrence(
        seriesID: UUID,
        originalStart: Date,
        newStart: Date,
        newEnd: Date?,
        actor: ChangeActor,
        requestID: UUID? = nil,
        allowOverlaps: Bool = false
    ) -> OperationOutcome {
        if let done = processed(requestID) { return done }
        guard let series = store.activity(id: seriesID), !series.isDeleted else { return .notFound(seriesID) }
        guard series.recurrence != nil else { return .invalid(.invalidRecurrence("Not a recurring activity")) }
        var changed = series
        changed.exceptions.removeAll { $0.originalStart == originalStart }
        changed.exceptions.append(RecurrenceException(
            originalStart: originalStart,
            change: .rescheduled(start: newStart, end: newEnd),
            recordedAt: now(),
            source: actor.source
        ))
        return apply([Change(action: .occurrenceRescheduled, before: series, after: changed, occurrenceStart: originalStart)],
                     actor: actor, requestID: requestID, allowOverlaps: allowOverlaps)
    }

    // MARK: - Batches

    /// A planned change inside a batch, such as "add haircut" plus "move gym" (spec §32).
    public enum BatchItem: Sendable {
        case create(Activity)
        case update(UUID, Activity)
    }

    /// Checks all items together, then applies all or none.
    public func applyBatch(_ items: [BatchItem], actor: ChangeActor, requestID: UUID? = nil, allowOverlaps: Bool = false) -> OperationOutcome {
        if let done = processed(requestID) { return done }
        var changes: [Change] = []
        for item in items {
            switch item {
            case .create(let activity):
                var new = activity
                new.version = 1
                new.createdAt = now()
                changes.append(Change(action: .created, before: nil, after: new))
            case .update(let id, let activity):
                guard let current = store.activity(id: id), !current.isDeleted else { return .notFound(id) }
                var changed = activity
                changed.id = id
                changed.createdAt = current.createdAt
                changes.append(Change(action: .updated, before: current, after: changed))
            }
        }
        return apply(changes, actor: actor, requestID: requestID, allowOverlaps: allowOverlaps)
    }

    // MARK: - Undo

    /// Reverts every change of a batch, refusing if any item was changed again afterwards (spec §53).
    public func undo(batchID: UUID, actor: ChangeActor, requestID: UUID? = nil, allowOverlaps: Bool = false) -> OperationOutcome {
        if let done = processed(requestID) { return done }
        let entries = store.history().filter { $0.batchID == batchID && $0.action != .undone }
        guard !entries.isEmpty else { return .notFound(batchID) }
        if entries.allSatisfy({ $0.undoneBy != nil }) {
            return .noChangeNeeded(reason: "Already undone", existingEntry: entries.first)
        }

        var changes: [Change] = []
        for entry in entries.reversed() {
            guard let id = entry.activityID else { continue }
            let current = store.activity(id: id)
            if let after = entry.after, let current, current.version != after.version {
                return .stale(current: current)
            }
            var target: Activity
            if let before = entry.before {
                target = before
            } else if let current {
                target = current
                target.deletedAt = now()
            } else {
                continue
            }
            if let current { target.version = current.version }
            changes.append(Change(action: .undone, before: current, after: target, reverts: entry.id))
        }
        return apply(changes, actor: actor, requestID: requestID, allowOverlaps: allowOverlaps)
    }

    // MARK: - Categories and preferences

    public func saveCategory(_ category: ActivityCategory) -> Result<ActivityCategory, StoreError> {
        var updated = category
        updated.updatedAt = now()
        do {
            try store.save(updated)
            guard store.category(id: updated.id) == updated else { return .failure(.verificationFailed) }
            return .success(updated)
        } catch let error as StoreError {
            return .failure(error)
        } catch {
            return .failure(.writeFailed(String(describing: error)))
        }
    }

    /// Deletes a category without deleting its activities; they become uncategorised (spec §21).
    public func deleteCategory(_ id: UUID, actor: ChangeActor, requestID: UUID? = nil) -> OperationOutcome {
        if let done = processed(requestID) { return done }
        guard var category = store.category(id: id), category.deletedAt == nil else { return .notFound(id) }
        let changes = store.activities(includeDeleted: false)
            .filter { $0.categoryID == id }
            .map { activity -> Change in
                var changed = activity
                changed.categoryID = nil
                return Change(action: .categoryChanged, before: activity, after: changed)
            }
        let outcome = changes.isEmpty
            ? .completed(OperationReceipt(batchID: UUID(), historyEntryIDs: [], activities: []))
            : apply(changes, actor: actor, requestID: requestID, allowOverlaps: true)
        guard outcome.isCompleted else { return outcome }
        category.deletedAt = now()
        if case .failure(let error) = saveCategory(category) { return .failed("Category not deleted: \(error)") }
        return outcome
    }

    public func updatePreferences(actor: ChangeActor, _ mutate: (inout UserPreferences) -> Void) -> Result<UserPreferences, StoreError> {
        var prefs = store.preferences()
        mutate(&prefs)
        prefs.updatedAt = now()
        do {
            try store.save(prefs)
            guard store.preferences() == prefs else { return .failure(.verificationFailed) }
            try store.save([HistoryEntry(timestamp: now(), action: .preferencesChanged, actor: actor, activityID: nil,
                                         before: nil, after: nil, requestID: nil, batchID: UUID())])
            return .success(prefs)
        } catch let error as StoreError {
            return .failure(error)
        } catch {
            return .failure(.writeFailed(String(describing: error)))
        }
    }

    // MARK: - Core apply

    struct Change {
        var action: HistoryAction
        var before: Activity?
        var after: Activity
        var occurrenceStart: Date? = nil
        var reverts: UUID? = nil
    }

    private func processed(_ requestID: UUID?) -> OperationOutcome? {
        guard let requestID, let receipt = store.receipt(forRequest: requestID) else { return nil }
        return .alreadyApplied(receipt)
    }

    private func lastEntry(for id: UUID, action: HistoryAction) -> HistoryEntry? {
        store.history().last { $0.activityID == id && $0.action == action }
    }

    private func validate(_ activity: Activity) -> ValidationIssue? {
        if activity.deletedAt != nil { return nil }
        if activity.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return .emptyTitle }
        switch activity.kind {
        case .event, .reminder, .alarm:
            if activity.start == nil { return .missingStart }
        case .allDayEvent:
            if activity.day == nil { return .missingDay }
        case .task, .deadline:
            break
        }
        if let start = activity.start, let end = activity.end, end < start { return .endBeforeStart }
        if let first = activity.day, let last = activity.endDay, last < first { return .endBeforeStart }
        if let categoryID = activity.categoryID {
            guard let category = store.category(id: categoryID), category.deletedAt == nil else { return .unknownCategory(categoryID) }
        }
        if let rule = activity.recurrence {
            if activity.start == nil { return .invalidRecurrence("A recurring activity needs a start time") }
            if let until = rule.until, let start = activity.start, until < start { return .invalidRecurrence("Ends before it starts") }
            if let count = rule.count, count < 1 { return .invalidRecurrence("Count must be at least 1") }
            if rule.weekdays.contains(where: { !(1...7).contains($0) }) { return .invalidRecurrence("Invalid weekday") }
        }
        return nil
    }

    /// Checks `subjects` against the calendar as it would be after `pending` changes are applied.
    private func conflicts(for subjects: [Activity], against existing: [Activity], pending: [Activity] = []) -> [Conflict] {
        var hypothetical = Dictionary(existing.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for change in pending { hypothetical[change.id] = change }
        for subject in subjects { hypothetical[subject.id] = subject }
        let everyone = Array(hypothetical.values).filter { !$0.isDeleted }
        return subjects.flatMap { subject -> [Conflict] in
            guard let start = subject.start else { return [] }
            let windowEnd: Date
            if let rule = subject.recurrence {
                windowEnd = rule.until ?? start.addingTimeInterval(conflictHorizon)
            } else {
                windowEnd = max(subject.end ?? start, start).addingTimeInterval(1)
            }
            var window = DateInterval(start: start.addingTimeInterval(-1), end: windowEnd)
            for exception in subject.exceptions {
                if case .rescheduled(let newStart, let newEnd) = exception.change {
                    window = DateInterval(start: min(window.start, newStart.addingTimeInterval(-1)), end: max(window.end, (newEnd ?? newStart).addingTimeInterval(1)))
                }
            }
            return ConflictChecker.conflicts(for: subject, among: everyone, window: window, currentTimeZone: currentTimeZone)
        }
    }

    private func apply(_ changes: [Change], actor: ChangeActor, requestID: UUID?, allowOverlaps: Bool) -> OperationOutcome {
        if let done = processed(requestID) { return done }
        guard !changes.isEmpty else { return .noChangeNeeded(reason: "Nothing to change", existingEntry: nil) }

        for change in changes {
            if let issue = validate(change.after) { return .invalid(issue) }
        }

        if !allowOverlaps {
            let timeSubjects = changes
                .filter { change in
                    guard change.after.deletedAt == nil else { return false }
                    guard let before = change.before, before.deletedAt == nil else { return true }
                    return before.start != change.after.start || before.end != change.after.end
                        || before.recurrence != change.after.recurrence || before.exceptions != change.after.exceptions
                        || before.kind != change.after.kind
                }
                .map(\.after)
            let found = conflicts(for: timeSubjects, against: store.activities(includeDeleted: false), pending: changes.map(\.after))
            if !found.isEmpty { return .conflicts(found) }
        }

        let timestamp = now()
        let batchID = UUID()
        var saved: [Activity] = []
        var entries: [HistoryEntry] = []
        for change in changes {
            var after = change.after
            after.updatedAt = timestamp
            after.version = (change.before?.version ?? 0) + 1
            if change.action == .created { after.createdAt = timestamp }
            saved.append(after)
            entries.append(HistoryEntry(
                timestamp: timestamp,
                action: change.action,
                actor: actor,
                activityID: after.id,
                before: change.before,
                after: after,
                requestID: requestID,
                batchID: batchID,
                reverts: change.reverts,
                occurrenceStart: change.occurrenceStart
            ))
        }

        do {
            try store.save(saved)
        } catch {
            return .failed("Not saved: \(error)")
        }

        // Verify the save by reading it back (spec §28 step 10).
        for activity in saved where store.activity(id: activity.id) != activity {
            rollback(changes)
            return .failed("Saved data could not be verified; the change was rolled back")
        }

        let undoneEntries: [HistoryEntry] = changes.compactMap { change in
            guard let reverted = change.reverts, var original = store.historyEntry(id: reverted) else { return nil }
            original.undoneBy = entries.first { $0.reverts == reverted }?.id
            return original
        }

        let receipt = OperationReceipt(batchID: batchID, historyEntryIDs: entries.map(\.id), activities: saved)
        do {
            try store.save(entries + undoneEntries)
            if let requestID { try store.saveReceipt(receipt, forRequest: requestID) }
        } catch {
            rollback(changes)
            return .failed("History could not be written; the change was rolled back")
        }
        return .completed(receipt)
    }

    private func rollback(_ changes: [Change]) {
        var restore: [Activity] = []
        for change in changes {
            if let before = change.before {
                restore.append(before)
            } else {
                var removed = change.after
                removed.deletedAt = now()
                restore.append(removed)
            }
        }
        try? store.save(restore)
    }
}

extension ChangeActor {
    var source: ActivitySource {
        switch self {
        case .user, .system: return .manual
        case .assistant: return .assistant
        case .canvas: return .canvas
        case .sync: return .sync
        }
    }
}
