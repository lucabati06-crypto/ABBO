import Foundation
import ABBOCore

/// Reads assignments from Canvas through official access only: a personal access token with the REST API,
/// or the calendar feed (ICS) link. Read-only: ABBO never submits work or messages anyone (spec §42).
@MainActor
final class CanvasService {
    enum Mode: String, CaseIterable {
        case apiToken = "API token"
        case calendarFeed = "Calendar feed link"
    }

    enum SyncError: LocalizedError {
        case notConfigured
        case badURL
        case http(Int)
        case network(String)

        var errorDescription: String? {
            switch self {
            case .notConfigured: return "Canvas is not connected."
            case .badURL: return "The Canvas address isn't valid."
            case .http(401): return "Canvas rejected the token (it may have expired; Loyola student tokens can last 30 days)."
            case .http(let code): return "Canvas answered with error \(code)."
            case .network(let message): return "Canvas couldn't be reached: \(message)"
            }
        }
    }

    private let defaults = UserDefaults.standard
    var baseURL: String {
        get { defaults.string(forKey: "canvas.baseURL") ?? "" }
        set { defaults.set(newValue, forKey: "canvas.baseURL") }
    }
    var feedURL: String {
        get { defaults.string(forKey: "canvas.feedURL") ?? "" }
        set { defaults.set(newValue, forKey: "canvas.feedURL") }
    }
    var mode: Mode {
        get { Mode(rawValue: defaults.string(forKey: "canvas.mode") ?? "") ?? .apiToken }
        set { defaults.set(newValue.rawValue, forKey: "canvas.mode") }
    }
    var isConfigured: Bool {
        switch mode {
        case .apiToken: return !baseURL.isEmpty && KeychainStore.read(.canvasToken)?.isEmpty == false
        case .calendarFeed: return !feedURL.isEmpty
        }
    }
    private(set) var lastSuccess: Date? {
        get { defaults.object(forKey: "canvas.lastSuccess") as? Date }
        set { defaults.set(newValue, forKey: "canvas.lastSuccess") }
    }
    private(set) var lastError: String? {
        get { defaults.string(forKey: "canvas.lastError") }
        set { defaults.set(newValue, forKey: "canvas.lastError") }
    }

    func disconnect() {
        KeychainStore.delete(.canvasToken)
        baseURL = ""
        feedURL = ""
        lastSuccess = nil
        lastError = nil
    }

    /// Fetches items and reconciles them with the calendar. Returns an honest summary for the assistant and the UI.
    func sync(engine: CalendarEngine) async -> (summary: String, changed: Bool) {
        guard isConfigured else { return ("Canvas is not connected. Nothing was checked.", false) }
        let items: [CanvasItem]
        do {
            items = try await fetch(timeZone: engine.preferences.timeZone)
        } catch {
            let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            lastError = message
            return ("Canvas check failed: \(message) Nothing was changed.", false)
        }

        let store = engine.store
        let assignments = store.categories(includeDeleted: false).first { $0.name.lowercased() == "assignments" }?.id
        let plan = CanvasReconciler.plan(items: items, known: store.records(ExternalItem.self, kind: .externalItem),
                                         activities: store.activities(includeDeleted: true), assignmentsCategoryID: assignments,
                                         timeZone: engine.preferences.timeZone, now: Date())
        var notices: [InAppNotification] = []
        var decisions: [PendingDecision] = []
        var imported = 0, updated = 0, asked = 0, failed = 0
        let existingKeys = Set(store.records(InAppNotification.self, kind: .notification).compactMap(\.dedupeKey))

        for (item, action) in plan.actions {
            switch action {
            case .importNew(let activity, let notice):
                if engine.create(activity, actor: .canvas, requestID: AssistantService.stableID("canvas-import-\(item.externalID)"), allowOverlaps: true).isCompleted {
                    imported += 1
                    notices.append(InAppNotification(kind: .informational, title: "Canvas", body: notice, activityID: activity.id,
                                                     dedupeKey: "canvas-new-\(item.externalID)"))
                } else { failed += 1 }
            case .updateDue(let id, let due, let notice):
                if engine.update(id, actor: .canvas, allowOverlaps: true, { $0.dueDate = due }).isCompleted {
                    updated += 1
                    notices.append(InAppNotification(kind: .informational, title: "Canvas", body: notice, activityID: id,
                                                     dedupeKey: "canvas-due-\(item.externalID)-\(Int(due?.timeIntervalSince1970 ?? 0))"))
                } else { failed += 1 }
            case .askUser(let id, let question):
                let key = "canvas-ask-\(item.externalID)-\(Int(item.due?.timeIntervalSince1970 ?? 0))"
                guard !existingKeys.contains(key) else { continue }
                let decision = PendingDecision(question: question, activityID: id, activityVersion: store.activity(id: id)?.version)
                decisions.append(decision)
                notices.append(InAppNotification(kind: .actionRequired, title: "Canvas", body: question, activityID: id,
                                                 pendingDecisionID: decision.id, dedupeKey: key))
                asked += 1
            case .userRemoved(let externalID, let notice):
                notices.append(InAppNotification(kind: .informational, title: "Canvas", body: notice, dedupeKey: "canvas-removed-\(externalID)"))
            case .unchanged:
                break
            }
        }
        try? store.saveRecords(plan.updatedItems, kind: .externalItem)
        try? store.saveRecords(decisions, kind: .pendingDecision)
        try? store.saveRecords(notices.filter { $0.dedupeKey.map { !existingKeys.contains($0) } ?? true }, kind: .notification)
        lastSuccess = Date()
        lastError = nil
        var summary = "Canvas checked: \(items.count) items, \(imported) new, \(updated) updated, \(asked) need your decision."
        if failed > 0 { summary += " \(failed) could not be saved." }
        return (summary, imported + updated + asked > 0)
    }

    private func fetch(timeZone: TimeZone) async throws -> [CanvasItem] {
        switch mode {
        case .calendarFeed:
            guard let url = URL(string: feedURL.replacingOccurrences(of: "webcal://", with: "https://")) else { throw SyncError.badURL }
            let text = String(decoding: try await get(url, token: nil), as: UTF8.self)
            return ICSParser.parse(text, defaultTimeZone: timeZone).map { event in
                CanvasItem(externalID: event.uid ?? "\(event.title)-\(event.start?.timeIntervalSince1970 ?? 0)",
                           title: event.title, due: event.start ?? event.allDayStart?.startOfDay(in: timeZone), url: nil)
            }
        case .apiToken:
            guard let token = KeychainStore.read(.canvasToken), let base = URL(string: baseURL) else { throw SyncError.notConfigured }
            let coursesURL = base.appending(path: "api/v1/courses").appending(queryItems: [
                URLQueryItem(name: "enrollment_state", value: "active"), URLQueryItem(name: "per_page", value: "100")
            ])
            let courses = try JSONDecoder().decode([JSONValue].self, from: try await get(coursesURL, token: token))
            let iso = ISO8601DateFormatter()
            var items: [CanvasItem] = []
            for course in courses {
                guard let id = course["id"]?.int else { continue }
                let name = course["name"]?.string
                let url = base.appending(path: "api/v1/courses/\(id)/assignments").appending(queryItems: [
                    URLQueryItem(name: "bucket", value: "future"), URLQueryItem(name: "per_page", value: "100")
                ])
                guard let data = try? await get(url, token: token),
                      let assignments = try? JSONDecoder().decode([JSONValue].self, from: data) else { continue }
                for assignment in assignments {
                    guard let assignmentID = assignment["id"]?.int, let title = assignment["name"]?.string else { continue }
                    items.append(CanvasItem(externalID: "assignment-\(assignmentID)", title: title, courseName: name,
                                            due: assignment["due_at"]?.string.flatMap(iso.date(from:)),
                                            url: assignment["html_url"]?.string))
                }
            }
            return items
        }
    }

    private func get(_ url: URL, token: String?) async throws -> Data {
        var request = URLRequest(url: url)
        request.timeoutInterval = 30
        if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard (200..<300).contains(status) else { throw SyncError.http(status) }
            return data
        } catch let error as SyncError {
            throw error
        } catch {
            throw SyncError.network(error.localizedDescription)
        }
    }
}
