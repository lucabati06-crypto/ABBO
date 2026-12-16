import Foundation
import SwiftData
import ABBOCore

/// One persisted row. Domain values are stored as JSON so the schema stays stable while the
/// domain model grows. Every property has a default and nothing is marked unique, which keeps
/// the model compatible with CloudKit sync in version 0.8.
@Model
final class StoredRecord {
    var recordID: UUID = UUID()
    var kind: String = ""
    var payload: Data = Data()
    var updatedAt: Date = Date()

    init(recordID: UUID, kind: String, payload: Data, updatedAt: Date) {
        self.recordID = recordID
        self.kind = kind
        self.payload = payload
        self.updatedAt = updatedAt
    }
}

/// Row kinds for the engine's own tables. Generic records use `ABBOCore.RecordKind` raw values.
enum StoreKind: String {
    case activity, category, history, receipt, preferences
}

/// SwiftData-backed implementation of the engine's store. All writes go through `CalendarEngine`.
@MainActor
final class SwiftDataCalendarStore: CalendarStore {
    private let context: ModelContext
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()
    private static let preferencesID = UUID(uuidString: "00000000-0000-0000-0000-0000000000AB")!

    init(context: ModelContext) {
        self.context = context
        context.autosaveEnabled = false
    }

    // MARK: Generic helpers

    private func rows(_ kind: StoreKind) -> [StoredRecord] { rows(raw: kind.rawValue) }

    private func rows(raw: String) -> [StoredRecord] {
        let descriptor = FetchDescriptor<StoredRecord>(predicate: #Predicate { $0.kind == raw })
        return (try? context.fetch(descriptor)) ?? []
    }

    private func row(_ kind: StoreKind, id: UUID) -> StoredRecord? { row(raw: kind.rawValue, id: id) }

    private func row(raw: String, id: UUID) -> StoredRecord? {
        var descriptor = FetchDescriptor<StoredRecord>(predicate: #Predicate { $0.kind == raw && $0.recordID == id })
        descriptor.fetchLimit = 1
        return try? context.fetch(descriptor).first
    }

    private func decode<T: Decodable>(_ type: T.Type, _ record: StoredRecord?) -> T? {
        guard let record else { return nil }
        return try? decoder.decode(type, from: record.payload)
    }

    private func upsert<T: Encodable>(_ value: T, kind: StoreKind, id: UUID) throws {
        upsertData(try encoder.encode(value), raw: kind.rawValue, id: id)
    }

    private func upsertData(_ data: Data, raw: String, id: UUID) {
        if let existing = row(raw: raw, id: id) {
            existing.payload = data
            existing.updatedAt = Date()
        } else {
            context.insert(StoredRecord(recordID: id, kind: raw, payload: data, updatedAt: Date()))
        }
    }

    /// Runs `body` and saves, or discards every pending change if anything fails.
    private func transaction(_ body: () throws -> Void) throws {
        do {
            try body()
            try context.save()
        } catch {
            context.rollback()
            throw StoreError.writeFailed(String(describing: error))
        }
    }

    // MARK: CalendarStore

    func activity(id: UUID) -> Activity? { decode(Activity.self, row(.activity, id: id)) }

    func activities(includeDeleted: Bool) -> [Activity] {
        rows(.activity)
            .compactMap { decode(Activity.self, $0) }
            .filter { includeDeleted || !$0.isDeleted }
    }

    func save(_ activities: [Activity]) throws {
        try transaction {
            for activity in activities { try upsert(activity, kind: .activity, id: activity.id) }
        }
    }

    func category(id: UUID) -> ActivityCategory? { decode(ActivityCategory.self, row(.category, id: id)) }

    func categories(includeDeleted: Bool) -> [ActivityCategory] {
        rows(.category)
            .compactMap { decode(ActivityCategory.self, $0) }
            .filter { includeDeleted || $0.deletedAt == nil }
            .sorted { $0.sortOrder < $1.sortOrder }
    }

    func save(_ category: ActivityCategory) throws {
        try transaction { try upsert(category, kind: .category, id: category.id) }
    }

    func historyEntry(id: UUID) -> HistoryEntry? { decode(HistoryEntry.self, row(.history, id: id)) }

    func history() -> [HistoryEntry] {
        rows(.history).compactMap { decode(HistoryEntry.self, $0) }.sorted { $0.timestamp < $1.timestamp }
    }

    func save(_ entries: [HistoryEntry]) throws {
        try transaction {
            for entry in entries { try upsert(entry, kind: .history, id: entry.id) }
        }
    }

    func receipt(forRequest requestID: UUID) -> OperationReceipt? {
        decode(OperationReceipt.self, row(.receipt, id: requestID))
    }

    func saveReceipt(_ receipt: OperationReceipt, forRequest requestID: UUID) throws {
        try transaction { try upsert(receipt, kind: .receipt, id: requestID) }
    }

    func preferences() -> UserPreferences {
        decode(UserPreferences.self, row(.preferences, id: Self.preferencesID)) ?? UserPreferences()
    }

    func save(_ preferences: UserPreferences) throws {
        try transaction { try upsert(preferences, kind: .preferences, id: Self.preferencesID) }
    }

    func recordData(kind: String) -> [UUID: Data] {
        Dictionary(rows(raw: kind).map { ($0.recordID, $0.payload) }, uniquingKeysWith: { _, last in last })
    }

    func saveRecordData(_ items: [UUID: Data], kind: String) throws {
        try transaction {
            for (id, data) in items { upsertData(data, raw: kind, id: id) }
        }
    }

    func deleteRecord(id: UUID, kind: String) throws {
        try transaction {
            if let existing = row(raw: kind, id: id) { context.delete(existing) }
        }
    }

    /// Every row, for backups.
    func exportAll() -> [BackupRow] {
        ((try? context.fetch(FetchDescriptor<StoredRecord>())) ?? []).map {
            BackupRow(id: $0.recordID, kind: $0.kind, payload: $0.payload, updatedAt: $0.updatedAt)
        }
    }

    /// Replaces every row with the backup's content, all or nothing.
    func replaceAll(with rows: [BackupRow]) throws {
        try transaction {
            for existing in (try context.fetch(FetchDescriptor<StoredRecord>())) { context.delete(existing) }
            for row in rows {
                context.insert(StoredRecord(recordID: row.id, kind: row.kind, payload: row.payload, updatedAt: row.updatedAt))
            }
        }
    }

    /// Seeds the default categories on first launch only.
    func seedIfNeeded() {
        guard rows(.category).isEmpty else { return }
        for category in ActivityCategory.defaults() { try? save(category) }
    }
}

struct BackupRow: Codable {
    var id: UUID
    var kind: String
    var payload: Data
    var updatedAt: Date
}
