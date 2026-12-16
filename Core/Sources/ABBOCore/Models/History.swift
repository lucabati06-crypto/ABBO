import Foundation

/// Who caused a change. Shown in History and used for Canvas reconciliation (spec §44).
public enum ChangeActor: String, Codable, Sendable {
    case user        // manual edit in the interface
    case assistant   // operation executed from a chat request
    case canvas
    case sync
    case system
}

public enum HistoryAction: String, Codable, Sendable {
    case created
    case updated
    case moved
    case deleted
    case restored
    case completed
    case reopened
    case occurrenceCancelled
    case occurrenceRescheduled
    case categoryChanged
    case preferencesChanged
    case undone
}

/// One row of the audit log (spec §53). Keeps the state before and after.
public struct HistoryEntry: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var timestamp: Date
    public var action: HistoryAction
    public var actor: ChangeActor
    public var activityID: UUID?
    public var before: Activity?
    public var after: Activity?
    /// The request that caused it, for duplicate protection (spec §72 "Doppio invio").
    public var requestID: UUID?
    /// Groups entries applied together, such as "move gym and add haircut" (spec §32).
    public var batchID: UUID
    /// Set when this entry has been undone, pointing at the undo entry.
    public var undoneBy: UUID?
    /// For `.undone` entries, the entry that was reverted.
    public var reverts: UUID?
    /// For occurrence changes, which occurrence.
    public var occurrenceStart: Date?

    public init(
        id: UUID = UUID(),
        timestamp: Date,
        action: HistoryAction,
        actor: ChangeActor,
        activityID: UUID?,
        before: Activity?,
        after: Activity?,
        requestID: UUID?,
        batchID: UUID,
        undoneBy: UUID? = nil,
        reverts: UUID? = nil,
        occurrenceStart: Date? = nil
    ) {
        self.id = id
        self.timestamp = timestamp
        self.action = action
        self.actor = actor
        self.activityID = activityID
        self.before = before
        self.after = after
        self.requestID = requestID
        self.batchID = batchID
        self.undoneBy = undoneBy
        self.reverts = reverts
        self.occurrenceStart = occurrenceStart
    }
}
