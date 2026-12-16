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

    /// Generic storage for the other entities (messages, memory, goals, notifications…), keyed by kind.
    func recordData(kind: String) -> [UUID: Data]
    func saveRecordData(_ items: [UUID: Data], kind: String) throws
    func deleteRecord(id: UUID, kind: String) throws
}

/// Typed access on top of the generic record storage.
@MainActor
public extension CalendarStore {
    func records<T: Decodable>(_ type: T.Type, kind: RecordKind) -> [T] {
        let decoder = JSONDecoder()
        return recordData(kind: kind.rawValue).values.compactMap { try? decoder.decode(T.self, from: $0) }
    }

    func saveRecords<T: Encodable & Identifiable>(_ items: [T], kind: RecordKind) throws where T.ID == UUID {
        let encoder = JSONEncoder()
        var data: [UUID: Data] = [:]
        for item in items { data[item.id] = try encoder.encode(item) }
        try saveRecordData(data, kind: kind.rawValue)
    }

    func deleteRecord(id: UUID, kind: RecordKind) throws {
        try deleteRecord(id: id, kind: kind.rawValue)
    }
}

/// Kinds of generic records.
public enum RecordKind: String, Sendable, CaseIterable {
    case message, memory, goal, statistics, notification, pendingDecision
    case externalAccount, externalItem, attachment, usage
}

@MainActor
public final class InMemoryCalendarStore: CalendarStore {
    private var activityTable: [UUID: Activity] = [:]
    private var categoryTable: [UUID: ActivityCategory] = [:]
    private var historyRows: [HistoryEntry] = []
    private var receipts: [UUID: OperationReceipt] = [:]
    private var prefs: UserPreferences
    private var generic: [String: [UUID: Data]] = [:]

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

    public func recordData(kind: String) -> [UUID: Data] { generic[kind] ?? [:] }

    public func saveRecordData(_ items: [UUID: Data], kind: String) throws {
        try checkFailure()
        generic[kind, default: [:]].merge(items) { _, new in new }
    }

    public func deleteRecord(id: UUID, kind: String) throws {
        try checkFailure()
        generic[kind]?[id] = nil
    }
}
