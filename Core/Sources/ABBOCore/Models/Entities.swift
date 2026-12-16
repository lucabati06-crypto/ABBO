import Foundation

// Remaining logical entities from spec §70, stored through the generic record storage.

public struct Device: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var name: String
    public var platform: String
    public var lastSeenAt: Date
    public var revokedAt: Date?

    public init(id: UUID = UUID(), name: String, platform: String, lastSeenAt: Date = Date(), revokedAt: Date? = nil) {
        self.id = id
        self.name = name
        self.platform = platform
        self.lastSeenAt = lastSeenAt
        self.revokedAt = revokedAt
    }
}

public enum MessageRole: String, Codable, Sendable {
    case user, assistant, system
}

public enum InputMode: String, Codable, Sendable {
    case text, dictation, voiceConversation
}

/// A message in ABBO's single permanent conversation (spec §50).
public struct Message: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var role: MessageRole
    public var text: String
    public var inputMode: InputMode
    public var attachmentIDs: [UUID]
    /// Operation batches produced by this message, shown as operation cards (spec §52).
    public var batchIDs: [UUID]
    /// Set when this message asks the user something that is tracked as a pending decision.
    public var pendingDecisionID: UUID?
    public var isError: Bool
    public var createdAt: Date
    public var editedAt: Date?
    /// Deleting a message never deletes the activities it created (spec §51).
    public var deletedAt: Date?

    public init(
        id: UUID = UUID(),
        role: MessageRole,
        text: String,
        inputMode: InputMode = .text,
        attachmentIDs: [UUID] = [],
        batchIDs: [UUID] = [],
        pendingDecisionID: UUID? = nil,
        isError: Bool = false,
        createdAt: Date = Date(),
        editedAt: Date? = nil,
        deletedAt: Date? = nil
    ) {
        self.id = id
        self.role = role
        self.text = text
        self.inputMode = inputMode
        self.attachmentIDs = attachmentIDs
        self.batchIDs = batchIDs
        self.pendingDecisionID = pendingDecisionID
        self.isError = isError
        self.createdAt = createdAt
        self.editedAt = editedAt
        self.deletedAt = deletedAt
    }
}

public struct Attachment: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var fileName: String
    public var contentType: String
    public var byteCount: Int
    /// Path inside ABBO's own Application Support folder.
    public var storedPath: String
    /// Text extracted locally, used for search and for the assistant.
    public var extractedText: String?
    public var createdAt: Date
    public var deletedAt: Date?

    public init(id: UUID = UUID(), fileName: String, contentType: String, byteCount: Int, storedPath: String,
                extractedText: String? = nil, createdAt: Date = Date(), deletedAt: Date? = nil) {
        self.id = id
        self.fileName = fileName
        self.contentType = contentType
        self.byteCount = byteCount
        self.storedPath = storedPath
        self.extractedText = extractedText
        self.createdAt = createdAt
        self.deletedAt = deletedAt
    }
}

public enum MemoryKind: String, Codable, Sendable, CaseIterable {
    /// Facts useful for organisation, such as gym opening hours (spec §47).
    case personal
    /// Behaviour rules the user gave explicitly, such as "remind me 15 minutes before training".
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

    public init(id: UUID = UUID(), kind: MemoryKind, origin: MemoryOrigin = .explicitRule, text: String,
                createdAt: Date = Date(), updatedAt: Date = Date(), deletedAt: Date? = nil) {
        self.id = id
        self.kind = kind
        self.origin = origin
        self.text = text
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.deletedAt = deletedAt
    }
}

public enum GoalMeasure: String, Codable, Sendable, CaseIterable {
    /// Counts scheduled time or sessions.
    case scheduled
    /// Counts only items marked completed (spec §58).
    case completed
}

public enum GoalPeriod: String, Codable, Sendable, CaseIterable {
    case week, month, year
}

public enum GoalUnit: String, Codable, Sendable, CaseIterable {
    case hours, sessions
}

public struct Goal: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var title: String
    public var categoryIDs: [UUID]
    public var measure: GoalMeasure
    public var period: GoalPeriod
    public var unit: GoalUnit
    public var target: Double
    public var createdAt: Date
    public var deletedAt: Date?

    public init(id: UUID = UUID(), title: String, categoryIDs: [UUID], measure: GoalMeasure, period: GoalPeriod,
                unit: GoalUnit, target: Double, createdAt: Date = Date(), deletedAt: Date? = nil) {
        self.id = id
        self.title = title
        self.categoryIDs = categoryIDs
        self.measure = measure
        self.period = period
        self.unit = unit
        self.target = target
        self.createdAt = createdAt
        self.deletedAt = deletedAt
    }
}

public struct ExternalAccount: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var service: String
    /// Base URL, such as https://loyno.instructure.com, or an ICS feed URL.
    public var baseURL: String
    public var lastSuccessfulSync: Date?
    public var lastError: String?

    public init(id: UUID = UUID(), service: String, baseURL: String, lastSuccessfulSync: Date? = nil, lastError: String? = nil) {
        self.id = id
        self.service = service
        self.baseURL = baseURL
        self.lastSuccessfulSync = lastSuccessfulSync
        self.lastError = lastError
    }
}

/// A record of an item seen in an external service, such as a Canvas assignment (spec §44).
public struct ExternalItem: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var service: String
    public var externalID: String
    public var activityID: UUID?
    /// Fingerprint of the last version seen, to detect changes.
    public var lastSeenHash: String
    public var lastSeenAt: Date
    /// Set when the user deleted the imported activity, so it is not imported again.
    public var userRemoved: Bool

    public init(id: UUID = UUID(), service: String, externalID: String, activityID: UUID?, lastSeenHash: String,
                lastSeenAt: Date, userRemoved: Bool = false) {
        self.id = id
        self.service = service
        self.externalID = externalID
        self.activityID = activityID
        self.lastSeenHash = lastSeenHash
        self.lastSeenAt = lastSeenAt
        self.userRemoved = userRemoved
    }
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

    public init(id: UUID = UUID(), question: String, activityID: UUID? = nil, occurrenceStart: Date? = nil,
                activityVersion: Int? = nil, createdAt: Date = Date(), resolvedAt: Date? = nil, resolution: String? = nil) {
        self.id = id
        self.question = question
        self.activityID = activityID
        self.occurrenceStart = occurrenceStart
        self.activityVersion = activityVersion
        self.createdAt = createdAt
        self.resolvedAt = resolvedAt
        self.resolution = resolution
    }
}

public enum InAppNotificationKind: String, Codable, Sendable {
    case actionRequired
    case informational
}

/// An entry in ABBO's own notification centre (spec §41). Dismissing the system banner never removes it.
public struct InAppNotification: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var kind: InAppNotificationKind
    public var title: String
    public var body: String
    public var activityID: UUID?
    public var pendingDecisionID: UUID?
    /// Prevents the same notice from being shown twice (spec §44 "Comunicazione già elaborata").
    public var dedupeKey: String?
    public var createdAt: Date
    public var readAt: Date?

    public init(id: UUID = UUID(), kind: InAppNotificationKind, title: String, body: String, activityID: UUID? = nil,
                pendingDecisionID: UUID? = nil, dedupeKey: String? = nil, createdAt: Date = Date(), readAt: Date? = nil) {
        self.id = id
        self.kind = kind
        self.title = title
        self.body = body
        self.activityID = activityID
        self.pendingDecisionID = pendingDecisionID
        self.dedupeKey = dedupeKey
        self.createdAt = createdAt
        self.readAt = readAt
    }
}

/// An archived statistics summary (spec §56).
public struct StatisticsSnapshot: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var period: GoalPeriod
    public var periodStart: Date
    public var generatedAt: Date
    public var report: StatisticsReport

    public init(id: UUID = UUID(), period: GoalPeriod, periodStart: Date, generatedAt: Date, report: StatisticsReport) {
        self.id = id
        self.period = period
        self.periodStart = periodStart
        self.generatedAt = generatedAt
        self.report = report
    }
}
