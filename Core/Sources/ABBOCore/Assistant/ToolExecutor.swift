import Foundation

/// The result of one tool call, returned to the model and used to build operation cards.
public struct ToolExecution: Sendable {
    public var result: JSONValue
    public var isError: Bool
    /// Batches saved by this call, shown as operation cards (spec §52).
    public var batchIDs: [UUID]
}

/// Executes the model's tool calls through the Calendar Engine. Never reports success that the engine did not confirm.
@MainActor
public final class ToolExecutor {
    public let engine: CalendarEngine
    private let now: () -> Date
    /// Supplied by the app when Canvas is connected.
    public var canvasSync: (@MainActor () async -> JSONValue)?
    /// Supplied by the app to show the import preview (spec §54).
    public var importProposal: (@MainActor (ImportProposal) -> Void)?

    public init(engine: CalendarEngine, now: @escaping () -> Date = Date.init) {
        self.engine = engine
        self.now = now
    }

    private var store: CalendarStore { engine.store }
    private var zone: TimeZone { engine.preferences.timeZone }

    struct InputError: Error { let message: String }

    // MARK: - Entry point

    /// `requestID` must be stable for the same tool call so a repeated submission does nothing twice.
    public func execute(name: String, input: JSONValue, requestID: UUID) async -> ToolExecution {
        do {
            switch name {
            case "search_calendar": return ok(try searchCalendar(input))
            case "create_activity": return outcome(engine.create(try buildNew(input), actor: .assistant, requestID: requestID, allowOverlaps: input["allow_overlap"]?.bool ?? false))
            case "update_activity": return try updateActivity(input, requestID: requestID)
            case "move_activity":
                let id = try uuid(input, "id")
                let end: Date?? = input["new_end"].map { try? parseDate($0.string) }
                return outcome(engine.move(id, toStart: try requiredDate(input, "new_start"), newEnd: end, actor: .assistant,
                                           requestID: requestID, allowOverlaps: input["allow_overlap"]?.bool ?? false))
            case "delete_activity": return outcome(engine.delete(try uuid(input, "id"), actor: .assistant, requestID: requestID))
            case "duplicate_activity":
                return outcome(engine.duplicate(try uuid(input, "id"), toStart: try optionalDate(input, "new_start"), actor: .assistant,
                                                requestID: requestID, allowOverlaps: input["allow_overlap"]?.bool ?? false))
            case "set_task_completed":
                return outcome(engine.setCompleted(try uuid(input, "id"), input["completed"]?.bool ?? true, actor: .assistant, requestID: requestID))
            case "cancel_occurrence":
                return outcome(engine.cancelOccurrence(seriesID: try uuid(input, "series_id"), originalStart: try requiredDate(input, "original_start"),
                                                       reason: input["reason"]?.string, actor: .assistant, requestID: requestID))
            case "reschedule_occurrence":
                return outcome(engine.rescheduleOccurrence(seriesID: try uuid(input, "series_id"), originalStart: try requiredDate(input, "original_start"),
                                                           newStart: try requiredDate(input, "new_start"), newEnd: try optionalDate(input, "new_end"),
                                                           actor: .assistant, requestID: requestID, allowOverlaps: input["allow_overlap"]?.bool ?? false))
            case "apply_changes": return try applyChanges(input, requestID: requestID)
            case "check_conflicts": return ok(try checkConflicts(input))
            case "find_free_slots": return ok(try findSlots(input))
            case "undo":
                return outcome(engine.undo(batchID: try uuid(input, "batch_id"), actor: .assistant, requestID: requestID,
                                           allowOverlaps: input["allow_overlap"]?.bool ?? false))
            case "get_history": return ok(history(input))
            case "update_preferences": return try updatePreferences(input)
            case "manage_category": return try manageCategory(input, requestID: requestID)
            case "remember": return try remember(input)
            case "forget": return try forget(input)
            case "ask_decision": return try askDecision(input)
            case "resolve_decision": return try resolveDecision(input)
            case "create_goal": return try createGoal(input)
            case "get_statistics": return ok(try statistics(input))
            case "propose_import": return try proposeImport(input)
            case "sync_canvas":
                guard let canvasSync else {
                    return ok(["status": "not_configured", "message": "Canvas is not connected. Nothing was checked."])
                }
                return ok(await canvasSync())
            default:
                return error("Unknown tool \(name)")
            }
        } catch let problem as InputError {
            return error(problem.message)
        } catch {
            return self.error(String(describing: error))
        }
    }

    // MARK: - Results

    private func ok(_ value: JSONValue) -> ToolExecution { ToolExecution(result: value, isError: false, batchIDs: []) }
    private func error(_ message: String) -> ToolExecution {
        ToolExecution(result: ["status": "invalid_input", "message": .string(message)], isError: true, batchIDs: [])
    }

    func outcome(_ outcome: OperationOutcome) -> ToolExecution {
        switch outcome {
        case .completed(let receipt):
            return ToolExecution(result: [
                "status": "completed",
                "batch_id": .string(receipt.batchID.uuidString),
                "saved": .array(receipt.activities.map(describe))
            ], isError: false, batchIDs: [receipt.batchID])
        case .alreadyApplied(let receipt):
            return ToolExecution(result: ["status": "already_applied", "batch_id": .string(receipt.batchID.uuidString),
                                          "message": "This exact request was already processed; nothing was done again."],
                                 isError: false, batchIDs: [])
        case .noChangeNeeded(let reason, let entry):
            var result: [String: JSONValue] = ["status": "no_change_needed", "reason": .string(reason)]
            if let entry {
                result["previously_done_at"] = .string(format(entry.timestamp))
                result["previously_done_by"] = .string(entry.actor.rawValue)
            }
            return ToolExecution(result: .object(result), isError: false, batchIDs: [])
        case .conflicts(let list):
            return ToolExecution(result: [
                "status": "conflict",
                "message": "Nothing was saved. Tell the user about the overlap and ask how to proceed. Do not move other items unless they ask.",
                "conflicts": .array(list.map { conflict in
                    ["with": describe(conflict.existing), "at": .string(format(conflict.subjectInterval.start))]
                })
            ], isError: false, batchIDs: [])
        case .invalid(let issue):
            return ToolExecution(result: ["status": "invalid", "issue": .string(String(describing: issue)), "message": "Nothing was saved."],
                                 isError: true, batchIDs: [])
        case .notFound(let id):
            return ToolExecution(result: ["status": "not_found", "id": .string(id.uuidString)], isError: true, batchIDs: [])
        case .stale(let current):
            return ToolExecution(result: ["status": "stale", "message": "The item changed after that operation; undo would overwrite newer changes. Nothing was changed.",
                                          "current": describe(current)], isError: false, batchIDs: [])
        case .failed(let message):
            return ToolExecution(result: ["status": "failed", "message": .string("Not saved: \(message)")], isError: true, batchIDs: [])
        }
    }

    // MARK: - Formatting

    func format(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = zone
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm EEE"
        return formatter.string(from: date)
    }

    func describe(_ activity: Activity) -> JSONValue {
        var result: [String: JSONValue] = [
            "id": .string(activity.id.uuidString),
            "title": .string(activity.title),
            "kind": .string(activity.kind.rawValue),
            "status": .string(activity.status.rawValue)
        ]
        if let start = activity.start { result["start"] = .string(format(start)) }
        if let end = activity.end { result["end"] = .string(format(end)) }
        if let day = activity.day { result["day"] = .string(day.description) }
        if let due = activity.dueDate { result["due"] = .string(format(due)) }
        if let category = activity.categoryID.flatMap(store.category(id:)) { result["category"] = .string(category.name) }
        if activity.recurrence != nil { result["recurring"] = true }
        if activity.timeZoneID != zone.identifier { result["time_zone"] = .string(activity.timeZoneID) }
        return .object(result)
    }

    func describe(_ occurrence: Occurrence) -> JSONValue {
        guard case .object(var result) = describe(occurrence.activity) else { return .null }
        if let start = occurrence.start { result["start"] = .string(format(start)) }
        result["end"] = occurrence.end.map { .string(format($0)) } ?? .null
        if occurrence.activity.recurrence != nil, let original = occurrence.originalStart {
            result["series_id"] = .string(occurrence.activity.id.uuidString)
            result["original_start"] = .string(format(original))
        }
        return .object(result)
    }

    // MARK: - Parsing

    func parseDate(_ text: String?, zoneOverride: TimeZone? = nil) throws -> Date {
        guard var text = text?.trimmingCharacters(in: .whitespaces), !text.isEmpty else { throw InputError(message: "Missing date") }
        // Drop a trailing weekday name the model may echo back from our own format.
        if let space = text.lastIndex(of: " "), text[text.index(after: space)...].allSatisfy(\.isLetter) {
            text = String(text[..<space])
        }
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime]
        if let date = iso.date(from: text) { return date }
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = iso.date(from: text) { return date }

        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = zoneOverride ?? zone
        for pattern in ["yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd'T'HH:mm", "yyyy-MM-dd HH:mm", "yyyy-MM-dd"] {
            formatter.dateFormat = pattern
            if let date = formatter.date(from: text) { return date }
        }
        throw InputError(message: "Unreadable date '\(text)'. Use YYYY-MM-DDTHH:MM.")
    }

    func requiredDate(_ input: JSONValue, _ key: String, zone: TimeZone? = nil) throws -> Date {
        guard let value = input[key]?.string else { throw InputError(message: "Missing \(key)") }
        return try parseDate(value, zoneOverride: zone)
    }

    func optionalDate(_ input: JSONValue, _ key: String, zone: TimeZone? = nil) throws -> Date? {
        guard let value = input[key]?.string, !value.isEmpty else { return nil }
        return try parseDate(value, zoneOverride: zone)
    }

    func uuid(_ input: JSONValue, _ key: String) throws -> UUID {
        guard let text = input[key]?.string, let id = UUID(uuidString: text) else { throw InputError(message: "Missing or invalid \(key)") }
        return id
    }

    func parseDay(_ text: String?) throws -> LocalDate? {
        guard let text, !text.isEmpty else { return nil }
        let parts = text.prefix(10).split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { throw InputError(message: "Unreadable day '\(text)'. Use YYYY-MM-DD.") }
        return LocalDate(year: parts[0], month: parts[1], day: parts[2])
    }

    func resolveCategory(_ value: String?) throws -> UUID? {
        guard let value, !value.isEmpty else { return nil }
        let categories = store.categories(includeDeleted: false)
        if let id = UUID(uuidString: value), categories.contains(where: { $0.id == id }) { return id }
        if let match = categories.first(where: { $0.name.compare(value, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame }) {
            return match.id
        }
        throw InputError(message: "Unknown category '\(value)'. Existing: \(categories.map(\.name).joined(separator: ", ")). Ask the user or use manage_category to create it.")
    }

    static let weekdayMap = ["sun": 1, "mon": 2, "tue": 3, "wed": 4, "thu": 5, "fri": 6, "sat": 7]

    func parseAlerts(_ value: JSONValue?) throws -> AlertOverride? {
        guard let items = value?.array else { return nil }
        return AlertOverride(rules: try items.map { item in
            let mode = AlertMode(rawValue: (item["mode"]?.string ?? "sound").replacingOccurrences(of: "_a", with: "A")) ?? .sound
            if let at = item["at"]?.string { return AlertRule(trigger: .at(try parseDate(at)), mode: mode) }
            return AlertRule(trigger: .minutesBefore(item["minutes_before"]?.int ?? 5), mode: mode)
        })
    }

    func parseRecurrence(_ value: JSONValue?, zone: TimeZone) throws -> RecurrenceRule? {
        guard let value, !value.isNull else { return nil }
        guard let frequency = value["frequency"]?.string.flatMap(RecurrenceRule.Frequency.init(rawValue:)) else {
            throw InputError(message: "recurrence.frequency must be daily, weekly, monthly or yearly")
        }
        let weekdays = Set((value["weekdays"]?.array ?? []).compactMap { $0.string.flatMap { Self.weekdayMap[$0.lowercased().prefix(3).description] } })
        let pauses = try (value["pauses"]?.array ?? []).map { pause -> RecurrenceRule.Pause in
            let from = try parseDate(pause["from"]?.string, zoneOverride: zone)
            var to = try parseDate(pause["to"]?.string, zoneOverride: zone)
            if pause["to"]?.string?.count == 10 { to = to.addingTimeInterval(86_400) }
            return RecurrenceRule.Pause(name: pause["name"]?.string, interval: DateInterval(start: from, end: max(from, to)))
        }
        return RecurrenceRule(frequency: frequency, interval: value["interval"]?.int ?? 1, weekdays: weekdays,
                              until: try optionalDate(value, "until", zone: zone), count: value["count"]?.int, pauses: pauses)
    }

    static func kind(_ text: String?) -> ActivityKind? {
        switch text {
        case "all_day", "allDayEvent", "all_day_event": return .allDayEvent
        case let value?: return ActivityKind(rawValue: value)
        default: return nil
        }
    }

    /// Applies the fields present in `input` onto `activity`.
    func apply(_ input: JSONValue, to activity: inout Activity) throws {
        if let title = input["title"]?.string { activity.title = title }
        if let kind = Self.kind(input["kind"]?.string) { activity.kind = kind }
        if let zoneName = input["time_zone"]?.string {
            guard TimeZone(identifier: zoneName) != nil else { throw InputError(message: "Unknown time zone \(zoneName)") }
            activity.timeZoneID = zoneName
        }
        if let floating = input["floating"]?.bool { activity.anchor = floating ? .floating : .fixedZone }
        let itemZone = activity.timeZone
        if input["start"] != nil {
            let oldDuration = activity.duration
            activity.start = try optionalDate(input, "start", zone: itemZone)
            if input["end"] == nil, let oldDuration, let start = activity.start { activity.end = start.addingTimeInterval(oldDuration) }
            if activity.start != nil { activity.day = nil }
        }
        if input["end"] != nil { activity.end = try optionalDate(input, "end", zone: itemZone) }
        if input["clear_end"]?.bool == true { activity.end = nil }
        if input["day"] != nil { activity.day = try parseDay(input["day"]?.string) }
        if input["end_day"] != nil { activity.endDay = try parseDay(input["end_day"]?.string) }
        if input["due"] != nil { activity.dueDate = try optionalDate(input, "due", zone: itemZone) }
        if let category = input["category"] {
            activity.categoryID = category.isNull ? nil : try resolveCategory(category.string)
        }
        if let location = input["location"]?.string { activity.location = location }
        if let notes = input["notes"]?.string { activity.notes = notes }
        if input["recurrence"] != nil { activity.recurrence = try parseRecurrence(input["recurrence"], zone: itemZone) }
        if input["alerts"] != nil { activity.alerts = try parseAlerts(input["alerts"]) }
        if let link = input["linked_activity_id"]?.string { activity.linkedActivityID = UUID(uuidString: link) }
    }

    func buildNew(_ input: JSONValue) throws -> Activity {
        guard let kind = Self.kind(input["kind"]?.string) else { throw InputError(message: "kind is required") }
        var activity = Activity(title: input["title"]?.string ?? "", kind: kind, timeZoneID: zone.identifier,
                                anchor: kind == .alarm ? .floating : .fixedZone, source: .assistant, createdAt: now(), updatedAt: now())
        try apply(input, to: &activity)
        if kind == .alarm, activity.alerts == nil {
            activity.alerts = AlertOverride(rules: [AlertRule(trigger: .minutesBefore(0), mode: .persistentAlarm)])
        }
        return activity
    }

    // MARK: - Tools

    func searchCalendar(_ input: JSONValue) throws -> JSONValue {
        let window = DateInterval(start: try requiredDate(input, "from"), end: try requiredDate(input, "to"))
        let category = try resolveCategory(input["category"]?.string)
        let query = input["query"]?.string?.lowercased()
        let names = Dictionary(store.categories(includeDeleted: false).map { ($0.id, $0.name.lowercased()) }, uniquingKeysWith: { a, _ in a })
        let found = engine.occurrences(in: window).filter { occurrence in
            let activity = occurrence.activity
            if let category, activity.categoryID != category { return false }
            guard let query, !query.isEmpty else { return true }
            let haystack = [activity.title, activity.notes, activity.location, activity.categoryID.flatMap { names[$0] }]
                .compactMap { $0?.lowercased() }
            return haystack.contains { $0.contains(query) }
        }
        return ["status": "ok", "count": .number(Double(found.count)), "items": .array(found.prefix(80).map(describe))]
    }

    func updateActivity(_ input: JSONValue, requestID: UUID) throws -> ToolExecution {
        let id = try uuid(input, "id")
        guard var draft = store.activity(id: id), !draft.isDeleted else { return outcome(.notFound(id)) }
        try apply(input, to: &draft)
        let final = draft
        return outcome(engine.update(id, actor: .assistant, requestID: requestID, allowOverlaps: input["allow_overlap"]?.bool ?? false) { $0 = final })
    }

    func applyChanges(_ input: JSONValue, requestID: UUID) throws -> ToolExecution {
        var items: [CalendarEngine.BatchItem] = []
        for create in input["create"]?.array ?? [] {
            items.append(.create(try buildNew(create)))
        }
        for update in input["update"]?.array ?? [] {
            let id = try uuid(update, "id")
            guard var draft = store.activity(id: id), !draft.isDeleted else { return outcome(.notFound(id)) }
            try apply(update, to: &draft)
            items.append(.update(id, draft))
        }
        guard !items.isEmpty else { throw InputError(message: "Nothing to apply") }
        return outcome(engine.applyBatch(items, actor: .assistant, requestID: requestID, allowOverlaps: input["allow_overlap"]?.bool ?? false))
    }

    func checkConflicts(_ input: JSONValue) throws -> JSONValue {
        let start = try requiredDate(input, "start")
        var probe = Activity(title: "probe", kind: .event, start: start, end: try optionalDate(input, "end"), timeZoneID: zone.identifier)
        if let exclude = input["exclude_id"]?.string.flatMap(UUID.init(uuidString:)) { probe.id = exclude }
        let conflicts = engine.conflicts(for: probe)
        return ["status": "ok", "conflicts": .array(conflicts.map { describe($0.existing) })]
    }

    func findSlots(_ input: JSONValue) throws -> JSONValue {
        let window = DateInterval(start: try requiredDate(input, "from"), end: try requiredDate(input, "to"))
        let duration = TimeInterval((input["duration_minutes"]?.int ?? 60) * 60)
        let allowed = try input["allowed_spans"]?.array?.map { span in
            DateInterval(start: try requiredDate(span, "from"), end: try requiredDate(span, "to"))
        }
        let gaps = engine.freeSlots(in: window, duration: duration, allowedSpans: allowed)
        return ["status": "ok", "note": "Nothing was booked.", "free_gaps": .array(gaps.map { ["from": .string(format($0.start)), "to": .string(format($0.end))] })]
    }

    func history(_ input: JSONValue) -> JSONValue {
        let query = input["query"]?.string?.lowercased()
        let limit = input["limit"]?.int ?? 20
        let entries = store.history().reversed().filter { entry in
            guard let query, !query.isEmpty else { return true }
            return [entry.after?.title, entry.before?.title].compactMap { $0?.lowercased() }.contains { $0.contains(query) }
        }.prefix(limit)
        return ["status": "ok", "entries": .array(entries.map { entry in
            var row: [String: JSONValue] = [
                "batch_id": .string(entry.batchID.uuidString),
                "action": .string(entry.action.rawValue),
                "by": .string(entry.actor.rawValue),
                "at": .string(format(entry.timestamp)),
                "undone": .bool(entry.undoneBy != nil)
            ]
            if let before = entry.before { row["before"] = describe(before) }
            if let after = entry.after { row["after"] = describe(after) }
            return .object(row)
        })]
    }

    func updatePreferences(_ input: JSONValue) throws -> ToolExecution {
        var problems: [String] = []
        let result = engine.updatePreferences(actor: .assistant) { prefs in
            if let value = input["ask_for_event_duration"]?.bool { prefs.askForEventDuration = value }
            if let minutes = input["default_alert_minutes"]?.int {
                let mode = input["default_alert_mode"]?.string.flatMap(AlertMode.init(rawValue:)) ?? prefs.defaultAlerts.first?.mode ?? .sound
                prefs.defaultAlerts = [AlertRule(trigger: .minutesBefore(minutes), mode: mode)]
            } else if let mode = input["default_alert_mode"]?.string.flatMap(AlertMode.init(rawValue:)) {
                prefs.defaultAlerts = prefs.defaultAlerts.map { AlertRule(trigger: $0.trigger, mode: mode) }
            }
            if let value = input["notification_language"]?.string { prefs.notificationLanguage = value }
            if let value = input["interface_language"]?.string { prefs.interfaceLanguage = value }
            if let value = input["time_zone"]?.string {
                if TimeZone(identifier: value) != nil { prefs.timeZoneID = value } else { problems.append("Unknown time zone \(value)") }
            }
            if let value = input["uses_24_hour_clock"]?.bool { prefs.uses24HourClock = value }
            if let value = input["first_weekday"]?.string { prefs.firstWeekday = value == "sun" ? 1 : 2 }
            if let value = input["appearance"]?.string.flatMap(AppearanceMode.init(rawValue:)) { prefs.appearance = value }
            if let value = input["personality"]?.string.flatMap(PersonalityStyle.init(rawValue:)) { prefs.personality = value }
            if let value = input["display_name"]?.string { prefs.displayName = value }
            if let value = input["speak_replies"]?.bool { prefs.speakReplies = value }
            if let value = input["learn_preferences"]?.bool { prefs.learnPreferences = value }
        }
        switch result {
        case .success:
            return ok(["status": problems.isEmpty ? "completed" : "partially_completed", "problems": .array(problems.map(JSONValue.string))])
        case .failure(let error):
            return ToolExecution(result: ["status": "failed", "message": .string("Settings not saved: \(error)")], isError: true, batchIDs: [])
        }
    }

    static let colorNames: [String: String] = [
        "red": "#FF3B30", "rosso": "#FF3B30", "rojo": "#FF3B30",
        "orange": "#FF9500", "arancione": "#FF9500", "naranja": "#FF9500",
        "yellow": "#FFCC00", "giallo": "#FFCC00", "amarillo": "#FFCC00",
        "green": "#34C759", "verde": "#34C759",
        "blue": "#007AFF", "blu": "#007AFF", "azul": "#007AFF",
        "light blue": "#32ADE6", "azzurro": "#32ADE6", "celeste": "#32ADE6",
        "purple": "#AF52DE", "viola": "#AF52DE", "morado": "#AF52DE",
        "pink": "#FF2D55", "rosa": "#FF2D55",
        "grey": "#8E8E93", "gray": "#8E8E93", "grigio": "#8E8E93", "gris": "#8E8E93",
        "brown": "#A2845E", "marrone": "#A2845E", "marrón": "#A2845E"
    ]

    func color(_ value: String?) throws -> String {
        guard let value = value?.trimmingCharacters(in: .whitespaces).lowercased(), !value.isEmpty else { throw InputError(message: "Missing color") }
        if value.hasPrefix("#"), value.count == 7 { return value.uppercased() }
        if let named = Self.colorNames[value] { return named }
        throw InputError(message: "Unknown color \(value). Use a hex code like #FF9500.")
    }

    func manageCategory(_ input: JSONValue, requestID: UUID) throws -> ToolExecution {
        let action = input["action"]?.string ?? ""
        if action == "create" {
            guard let name = input["name"]?.string, !name.isEmpty else { throw InputError(message: "Missing name") }
            let order = (store.categories(includeDeleted: false).map(\.sortOrder).max() ?? 0) + 1
            var category = ActivityCategory(name: name, colorHex: try color(input["color"]?.string ?? "grey"), sortOrder: order)
            category.alerts = try parseAlerts(input["alerts"])
            return saveCategoryResult(engine.saveCategory(category))
        }
        guard let id = try resolveCategory(input["category"]?.string), var category = store.category(id: id) else {
            throw InputError(message: "Missing category")
        }
        switch action {
        case "rename":
            guard let name = input["name"]?.string, !name.isEmpty else { throw InputError(message: "Missing name") }
            category.name = name
        case "recolor":
            category.colorHex = try color(input["color"]?.string)
        case "set_alerts":
            category.alerts = try parseAlerts(input["alerts"])
        case "delete":
            return outcome(engine.deleteCategory(id, actor: .assistant, requestID: requestID))
        default:
            throw InputError(message: "Unknown action \(action)")
        }
        return saveCategoryResult(engine.saveCategory(category))
    }

    private func saveCategoryResult(_ result: Result<ActivityCategory, StoreError>) -> ToolExecution {
        switch result {
        case .success(let category):
            return ok(["status": "completed", "category": ["id": .string(category.id.uuidString), "name": .string(category.name), "color": .string(category.colorHex)]])
        case .failure(let error):
            return ToolExecution(result: ["status": "failed", "message": .string("Category not saved: \(error)")], isError: true, batchIDs: [])
        }
    }

    func remember(_ input: JSONValue) throws -> ToolExecution {
        guard engine.preferences.learnPreferences || input["kind"]?.string == "operational" else {
            return ok(["status": "disabled", "message": "The user turned off learning new preferences."])
        }
        guard let text = input["text"]?.string, !text.isEmpty else { throw InputError(message: "Missing text") }
        let kind = MemoryKind(rawValue: input["kind"]?.string ?? "personal") ?? .personal
        var entry = MemoryEntry(kind: kind, text: text, createdAt: now(), updatedAt: now())
        if let replaces = input["replaces_id"]?.string.flatMap(UUID.init(uuidString:)),
           let existing = store.records(MemoryEntry.self, kind: .memory).first(where: { $0.id == replaces }) {
            entry.id = existing.id
            entry.createdAt = existing.createdAt
        }
        try store.saveRecords([entry], kind: .memory)
        return ok(["status": "completed", "memory_id": .string(entry.id.uuidString)])
    }

    func forget(_ input: JSONValue) throws -> ToolExecution {
        let id = try uuid(input, "memory_id")
        guard var entry = store.records(MemoryEntry.self, kind: .memory).first(where: { $0.id == id && $0.deletedAt == nil }) else {
            return outcome(.notFound(id))
        }
        entry.deletedAt = now()
        try store.saveRecords([entry], kind: .memory)
        return ok(["status": "completed"])
    }

    func askDecision(_ input: JSONValue) throws -> ToolExecution {
        guard let question = input["question"]?.string else { throw InputError(message: "Missing question") }
        let activityID = input["activity_id"]?.string.flatMap(UUID.init(uuidString:))
        let decision = PendingDecision(question: question, activityID: activityID,
                                       occurrenceStart: try optionalDate(input, "occurrence_start"),
                                       activityVersion: activityID.flatMap(store.activity(id:))?.version, createdAt: now())
        try store.saveRecords([decision], kind: .pendingDecision)
        let notice = InAppNotification(kind: .actionRequired, title: "ABBO needs your answer", body: question,
                                       activityID: activityID, pendingDecisionID: decision.id, createdAt: now())
        try store.saveRecords([notice], kind: .notification)
        return ok(["status": "completed", "decision_id": .string(decision.id.uuidString)])
    }

    func resolveDecision(_ input: JSONValue) throws -> ToolExecution {
        let id = try uuid(input, "decision_id")
        guard var decision = store.records(PendingDecision.self, kind: .pendingDecision).first(where: { $0.id == id }) else {
            return outcome(.notFound(id))
        }
        if decision.resolvedAt != nil {
            return ok(["status": "no_change_needed", "reason": "Already resolved", "resolution": .string(decision.resolution ?? "")])
        }
        var warning: JSONValue = .null
        if let activityID = decision.activityID, let version = decision.activityVersion {
            let current = store.activity(id: activityID)
            if current == nil || current!.isDeleted {
                warning = "The activity was deleted since the question; re-check with the user before acting."
            } else if current!.version != version {
                warning = .string("The activity changed since the question (now \(describe(current!).encodedString())). Re-check before acting.")
            }
        }
        decision.resolvedAt = now()
        decision.resolution = input["resolution"]?.string
        try store.saveRecords([decision], kind: .pendingDecision)
        var notices = store.records(InAppNotification.self, kind: .notification).filter { $0.pendingDecisionID == id && $0.readAt == nil }
        for index in notices.indices { notices[index].readAt = now() }
        try store.saveRecords(notices, kind: .notification)
        return ok(["status": "completed", "warning": warning])
    }

    func proposeImport(_ input: JSONValue) throws -> ToolExecution {
        guard let importProposal else {
            return ok(["status": "not_available", "message": "Import preview is not available here. Nothing was imported."])
        }
        let items = (input["items"]?.array ?? []).map { item -> ImportCandidate in
            do {
                let activity = try buildNew(item)
                return ImportCandidate(activity: activity, uncertain: item["uncertain"]?.bool ?? false, note: item["note"]?.string)
            } catch {
                let fallback = Activity(title: item["title"]?.string ?? "Untitled", kind: .task, timeZoneID: zone.identifier, source: .fileImport)
                return ImportCandidate(activity: fallback, uncertain: true, note: "Could not read: \((error as? InputError)?.message ?? "\(error)")")
            }
        }
        let proposal = ImportProposal(candidates: ImportPlanner.annotate(items, engine: engine),
                                      unrecognized: (input["unrecognized"]?.array ?? []).compactMap(\.string))
        importProposal(proposal)
        return ok(["status": "preview_shown", "count": .number(Double(items.count)),
                   "message": "The user is reviewing an editable preview. Nothing is imported until they confirm. Don't claim anything was added."])
    }

    func createGoal(_ input: JSONValue) throws -> ToolExecution {
        guard let title = input["title"]?.string,
              let measure = input["measure"]?.string.flatMap(GoalMeasure.init(rawValue:)),
              let period = input["period"]?.string.flatMap(GoalPeriod.init(rawValue:)),
              let unit = input["unit"]?.string.flatMap(GoalUnit.init(rawValue:)),
              let target = input["target"]?.double else {
            throw InputError(message: "Goal needs title, measure, period, unit and target")
        }
        let categories = try (input["categories"]?.array ?? []).compactMap { try resolveCategory($0.string) }
        let goal = Goal(title: title, categoryIDs: categories, measure: measure, period: period, unit: unit, target: target, createdAt: now())
        try store.saveRecords([goal], kind: .goal)
        return ok(["status": "completed", "goal_id": .string(goal.id.uuidString)])
    }

    func statistics(_ input: JSONValue) throws -> JSONValue {
        let period = input["period"]?.string.flatMap(GoalPeriod.init(rawValue:)) ?? .week
        let reference = try optionalDate(input, "date") ?? now()
        let prefs = engine.preferences
        let interval = StatisticsCalculator.period(period, containing: reference, timeZone: prefs.timeZone, firstWeekday: prefs.firstWeekday)
        let report = StatisticsCalculator.report(activities: store.activities(includeDeleted: true), history: store.history(),
                                                 period: interval, now: now(), timeZone: prefs.timeZone)
        let names = Dictionary(store.categories(includeDeleted: true).map { ($0.id.uuidString, $0.name) }, uniquingKeysWith: { a, _ in a })
        let byCategory: [String: JSONValue] = Dictionary(uniqueKeysWithValues: report.hoursByCategory.map { key, hours in
            (names[key] ?? "No category", JSONValue.number((hours * 10).rounded() / 10))
        })
        return [
            "status": "ok",
            "period": .string("\(format(interval.start)) to \(format(interval.end))"),
            "note": "Hours are scheduled time, not time actually spent.",
            "activities": .number(Double(report.activityCount)),
            "scheduled_hours": .number((report.scheduledHours * 10).rounded() / 10),
            "hours_by_category": .object(byCategory),
            "tasks_completed": .number(Double(report.tasksCompleted)),
            "tasks_open": .number(Double(report.tasksOpen)),
            "tasks_overdue": .number(Double(report.tasksOverdue)),
            "deadlines_met": .number(Double(report.deadlinesMet)),
            "deadlines_missed": .number(Double(report.deadlinesMissed)),
            "cancelled": .number(Double(report.cancelledCount)),
            "rescheduled": .number(Double(report.rescheduledCount))
        ]
    }
}
