import Foundation

public enum StoreError: Error, Equatable, Sendable {
    case writeFailed(String)
    case verificationFailed
}

/// Persistence boundary of the Calendar Engine. The app implements it with SwiftData;
/// tests use `InMemoryCalendarStore`. Only the engine writes through it (spec §69).
@MainActor
public protocol CalendarStore: AnyObject {
    func activity(id: UUID) -> Activity?
    /// All activities, including soft-deleted ones when asked.
    func activities(includeDeleted: Bool) -> [Activity]
    /// Saves every activity, or none of them.
    func save(_ activities: [Activity]) throws

    func category(id: UUID) -> ActivityCategory?
    func categories(includeDeleted: Bool) -> [ActivityCategory]
    func save(_ category: ActivityCategory) throws

    func historyEntry(id: UUID) -> HistoryEntry?
    func history() -> [HistoryEntry]
    func save(_ entries: [HistoryEntry]) throws

    /// Receipts of processed requests, so the same request never runs twice.
    func receipt(forRequest requestID: UUID) -> OperationReceipt?
    func saveReceipt(_ receipt: OperationReceipt, forRequest requestID: UUID) throws

    func preferences() -> UserPreferences
    func save(_ preferences: UserPreferences) throws
}

@MainActor
public final class InMemoryCalendarStore: CalendarStore {
    private var activityTable: [UUID: Activity] = [:]
    private var categoryTable: [UUID: ActivityCategory] = [:]
    private var historyRows: [HistoryEntry] = []
    private var receipts: [UUID: OperationReceipt] = [:]
    private var prefs: UserPreferences

    /// Set to make the next write fail, to test transparent error reporting (spec §67).
    public var failNextWrite = false

    public init(preferences: UserPreferences = UserPreferences()) {
        self.prefs = preferences
    }

    private func checkFailure() throws {
        if failNextWrite {
            failNextWrite = false
            throw StoreError.writeFailed("Simulated write failure")
        }
    }

    public func activity(id: UUID) -> Activity? { activityTable[id] }

    public func activities(includeDeleted: Bool) -> [Activity] {
        activityTable.values
            .filter { includeDeleted || !$0.isDeleted }
            .sorted { ($0.createdAt, $0.id.uuidString) < ($1.createdAt, $1.id.uuidString) }
    }

    public func save(_ activities: [Activity]) throws {
        try checkFailure()
        for activity in activities { activityTable[activity.id] = activity }
    }

    public func category(id: UUID) -> ActivityCategory? { categoryTable[id] }

    public func categories(includeDeleted: Bool) -> [ActivityCategory] {
        categoryTable.values
            .filter { includeDeleted || $0.deletedAt == nil }
            .sorted { $0.sortOrder < $1.sortOrder }
    }

    public func save(_ category: ActivityCategory) throws {
        try checkFailure()
        categoryTable[category.id] = category
    }

    public func historyEntry(id: UUID) -> HistoryEntry? { historyRows.first { $0.id == id } }
    public func history() -> [HistoryEntry] { historyRows }

    public func save(_ entries: [HistoryEntry]) throws {
        try checkFailure()
        for entry in entries {
            if let index = historyRows.firstIndex(where: { $0.id == entry.id }) {
                historyRows[index] = entry
            } else {
                historyRows.append(entry)
            }
        }
    }

    public func receipt(forRequest requestID: UUID) -> OperationReceipt? { receipts[requestID] }

    public func saveReceipt(_ receipt: OperationReceipt, forRequest requestID: UUID) throws {
        try checkFailure()
        receipts[requestID] = receipt
    }

    public func preferences() -> UserPreferences { prefs }

    public func save(_ preferences: UserPreferences) throws {
        try checkFailure()
        prefs = preferences
    }
}
