import Foundation

// Remaining logical entities from spec §70. They are defined now so the database schema is
// stable from version 0.1; the engines that use them arrive in later versions (see ROADMAP.md).

public struct UserProfile: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var createdAt: Date
    public init(id: UUID = UUID(), createdAt: Date = Date()) {
        self.id = id
        self.createdAt = createdAt
    }
}

public struct Device: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var name: String
    public var platform: String
    public var lastSeenAt: Date
    public var revokedAt: Date?
}

public struct Conversation: Codable, Hashable, Sendable, Identifiable {
    /// ABBO has a single permanent conversation (spec §50); this id is fixed per user.
    public var id: UUID
    public var createdAt: Date
}

public enum MessageRole: String, Codable, Sendable {
    case user, assistant, system
}

public enum InputMode: String, Codable, Sendable {
    case text, dictation, voiceConversation
}

public struct Message: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var conversationID: UUID
    public var role: MessageRole
    public var text: String
    public var inputMode: InputMode
    public var language: String?
    public var attachmentIDs: [UUID]
    /// History entries produced by this message, shown as operation cards (spec §52).
    public var historyEntryIDs: [UUID]
    public var createdAt: Date
    public var editedAt: Date?
    /// Deleting a message never deletes the activities it created (spec §51).
    public var deletedAt: Date?
}

public struct Attachment: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var fileName: String
    public var contentType: String
    public var byteCount: Int
    public var localPath: String?
    public var createdAt: Date
    public var deletedAt: Date?
}

public enum MemoryKind: String, Codable, Sendable {
    /// Facts useful for organisation, such as gym opening hours (spec §47).
    case personal
    /// Behaviour rules the user gave explicitly, such as "don't ask for durations".
    case operational
}

public enum MemoryOrigin: String, Codable, Sendable {
    case explicitRule
    case confirmedHabit
}

public struct MemoryEntry: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var kind: MemoryKind
    public var origin: MemoryOrigin
    public var text: String
    public var createdAt: Date
    public var updatedAt: Date
    public var deletedAt: Date?
}

public enum GoalMeasure: String, Codable, Sendable {
    /// Counts scheduled time or sessions.
    case scheduled
    /// Counts only items marked completed (spec §58).
    case completed
}

public enum GoalPeriod: String, Codable, Sendable {
    case week, month, year
}

public struct Goal: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var title: String
    public var categoryIDs: [UUID]
    public var measure: GoalMeasure
    public var period: GoalPeriod
    /// Hours when `isCount` is false, number of sessions when true.
    public var target: Double
    public var isCount: Bool
    public var createdAt: Date
    public var deletedAt: Date?
}

public struct StatisticsSnapshot: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var period: GoalPeriod
    public var periodStart: Date
    public var generatedAt: Date
    /// Encoded figures; the shape is defined by the Analytics Engine in version 0.9.
    public var payload: Data
}

public struct ExternalAccount: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var service: String
    public var displayName: String
    public var lastSuccessfulSync: Date?
    public var status: String
}

/// A record of an item seen in an external service, such as a Canvas assignment (spec §44).
public struct ExternalItem: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var accountID: UUID
    public var externalID: String
    public var activityID: UUID?
    public var lastSeenHash: String
    public var lastSeenAt: Date
    public var processedNoticeIDs: [String]
}

public enum SyncState: String, Codable, Sendable {
    case pending, sent, confirmed, conflicted
}

public struct SyncOperation: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var entityID: UUID
    public var entityType: String
    public var state: SyncState
    public var createdAt: Date
}

/// A question ABBO is waiting on the user to answer, kept until resolved (spec §46).
public struct PendingDecision: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var question: String
    public var activityID: UUID?
    public var occurrenceStart: Date?
    /// The activity version the question was asked about. A different current version means
    /// the user changed it in the meantime and the question must be re-checked.
    public var activityVersion: Int?
    public var createdAt: Date
    public var resolvedAt: Date?
    public var resolution: String?
}
