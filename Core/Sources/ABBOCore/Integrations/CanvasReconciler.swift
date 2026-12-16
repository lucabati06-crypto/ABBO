import Foundation

/// An assignment or event read from Canvas (REST API or calendar feed).
public struct CanvasItem: Hashable, Sendable {
    public var externalID: String
    public var title: String
    public var courseName: String?
    public var due: Date?
    public var url: String?

    public init(externalID: String, title: String, courseName: String? = nil, due: Date?, url: String? = nil) {
        self.externalID = externalID
        self.title = title
        self.courseName = courseName
        self.due = due
        self.url = url
    }

    var fingerprint: String {
        "\(title)|\(due.map { String(Int($0.timeIntervalSince1970)) } ?? "-")"
    }
}

/// What to do with one Canvas item, decided before anything is changed (spec §44).
public enum CanvasAction: Hashable, Sendable {
    case importNew(Activity, notice: String)
    case updateDue(activityID: UUID, newDue: Date?, notice: String)
    /// The user changed the date by hand; ask instead of overwriting.
    case askUser(activityID: UUID, question: String)
    /// The user deleted the imported item; record it once and never re-import.
    case userRemoved(externalID: String, notice: String)
    case unchanged
}

public struct CanvasPlan: Sendable {
    public var actions: [(item: CanvasItem, action: CanvasAction)]
    public var updatedItems: [ExternalItem]
}

public enum CanvasReconciler {
    public static let service = "canvas"

    public static func plan(
        items: [CanvasItem],
        known: [ExternalItem],
        activities: [Activity],
        assignmentsCategoryID: UUID?,
        timeZone: TimeZone,
        now: Date
    ) -> CanvasPlan {
        let knownByID = Dictionary(known.filter { $0.service == service }.map { ($0.externalID, $0) }, uniquingKeysWith: { a, _ in a })
        let activitiesByID = Dictionary(activities.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var actions: [(CanvasItem, CanvasAction)] = []
        var updated: [ExternalItem] = []

        for item in items {
            let label = item.courseName.map { "\(item.title) (\($0))" } ?? item.title
            guard var record = knownByID[item.externalID] else {
                let activity = Activity(
                    title: item.title,
                    kind: .deadline,
                    dueDate: item.due,
                    timeZoneID: timeZone.identifier,
                    categoryID: assignmentsCategoryID,
                    details: item.courseName,
                    notes: item.url,
                    source: .canvas,
                    externalID: item.externalID,
                    createdAt: now,
                    updatedAt: now
                )
                actions.append((item, .importNew(activity, notice: "New on Canvas: \(label).")))
                updated.append(ExternalItem(service: service, externalID: item.externalID, activityID: activity.id,
                                            lastSeenHash: item.fingerprint, lastSeenAt: now))
                continue
            }

            record.lastSeenAt = now
            defer { updated.append(record) }

            if record.userRemoved {
                actions.append((item, .unchanged))
                continue
            }
            guard let activityID = record.activityID, let activity = activitiesByID[activityID], !activity.isDeleted else {
                record.userRemoved = true
                actions.append((item, .userRemoved(externalID: item.externalID,
                                                   notice: "\(label) is still on Canvas, but you removed it from ABBO, so it stays removed.")))
                continue
            }
            if record.lastSeenHash == item.fingerprint {
                actions.append((item, .unchanged))
                continue
            }
            let previousDue = record.lastSeenHash.split(separator: "|").last.flatMap { Double($0) }.map { Date(timeIntervalSince1970: $0) }
            let userEdited = activity.dueDate != previousDue
            record.lastSeenHash = item.fingerprint
            if userEdited && activity.dueDate != item.due {
                actions.append((item, .askUser(activityID: activityID,
                                               question: "Canvas changed the due date of \(label), but you had changed it in ABBO. Which date should I keep?")))
            } else if activity.dueDate != item.due {
                actions.append((item, .updateDue(activityID: activityID, newDue: item.due, notice: "Canvas moved the due date of \(label).")))
            } else {
                actions.append((item, .unchanged))
            }
        }
        return CanvasPlan(actions: actions, updatedItems: updated)
    }
}
