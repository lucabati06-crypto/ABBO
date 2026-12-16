import Foundation

/// One item found in an attachment, waiting for the user's review (spec §54).
public struct ImportCandidate: Identifiable, Hashable, Sendable {
    public var id: UUID { activity.id }
    public var activity: Activity
    public var include: Bool = true
    public var uncertain: Bool
    public var note: String?
    public var isDuplicate: Bool = false
    public var conflicts: [String] = []
    public var problem: String?

    public init(activity: Activity, uncertain: Bool = false, note: String? = nil) {
        self.activity = activity
        self.uncertain = uncertain
        self.note = note
    }
}

public struct ImportProposal: Identifiable, Hashable, Sendable {
    public var id = UUID()
    public var candidates: [ImportCandidate]
    public var unrecognized: [String]

    public init(candidates: [ImportCandidate], unrecognized: [String] = []) {
        self.candidates = candidates
        self.unrecognized = unrecognized
    }
}

public enum ImportPlanner {
    /// Flags duplicates, overlaps and missing information before anything is saved.
    @MainActor
    public static func annotate(_ candidates: [ImportCandidate], engine: CalendarEngine) -> [ImportCandidate] {
        let existing = engine.store.activities(includeDeleted: false)
        return candidates.map { candidate in
            var item = candidate
            let activity = item.activity
            item.isDuplicate = existing.contains { other in
                other.title.compare(activity.title, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
                    && other.start == activity.start && other.day == activity.day && other.dueDate == activity.dueDate
            } || (activity.externalID != nil && existing.contains { $0.externalID == activity.externalID })
            if item.isDuplicate { item.include = false }
            item.conflicts = engine.conflicts(for: activity).prefix(3).map { $0.existing.activity.title }
            if [.event, .reminder, .alarm].contains(activity.kind), activity.start == nil {
                item.problem = "Missing start time"
            } else if activity.kind == .allDayEvent, activity.day == nil {
                item.problem = "Missing date"
            }
            if item.problem != nil { item.include = false }
            return item
        }
    }

    /// Saves the included candidates as one batch, so a single undo removes the whole import.
    @MainActor
    public static func commit(_ proposal: ImportProposal, engine: CalendarEngine, allowOverlaps: Bool) -> OperationOutcome {
        let items = proposal.candidates.filter(\.include).map { candidate -> CalendarEngine.BatchItem in
            var activity = candidate.activity
            if activity.source == .assistant { activity.source = .fileImport }
            return .create(activity)
        }
        guard !items.isEmpty else { return .noChangeNeeded(reason: "Nothing selected", existingEntry: nil) }
        return engine.applyBatch(items, actor: .user, requestID: AssistantService.stableID("import-\(proposal.id.uuidString)"), allowOverlaps: allowOverlaps)
    }
}
