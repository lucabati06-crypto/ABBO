import Foundation
import EventKit
import CryptoKit
import Observation
import ABBOCore

/// Copies ABBO's items into Apple Calendar (events) and Apple Reminders (reminders, alarms, tasks, deadlines),
/// in a calendar and a list called "ABBO". They sync through the user's own iCloud at no cost, so they appear on the
/// iPhone, in Apple's widgets, and ring with Apple's own alerts. ABBO stays the source: it only writes to its own
/// calendar and list, and never reads changes back from them.
@MainActor
@Observable
final class AppleCalendarMirror {
    static let calendarName = "ABBO"
    private static let enabledKey = "appleMirrorEnabled"
    private static let mapFile = "ABBO-apple-mirror.json"

    private let eventStore = EKEventStore()
    private(set) var status = ""
    private(set) var lastSync: Date?
    private(set) var isSyncing = false
    private var pending = false

    var isEnabled: Bool {
        get { UserDefaults.standard.object(forKey: Self.enabledKey) as? Bool ?? false }
        set { UserDefaults.standard.set(newValue, forKey: Self.enabledKey) }
    }

    var hasAccess: Bool {
        EKEventStore.authorizationStatus(for: .event) == .fullAccess && EKEventStore.authorizationStatus(for: .reminder) == .fullAccess
    }

    /// When the mirror is on and allowed, Apple sends the alerts (Mac and iPhone), so ABBO doesn't send them twice.
    var handlesAlerts: Bool { isEnabled && hasAccess }

    /// Asks macOS for Calendar and Reminders access. Returns true when both are allowed.
    func requestAccess() async -> Bool {
        let events = (try? await eventStore.requestFullAccessToEvents()) ?? false
        let reminders = (try? await eventStore.requestFullAccessToReminders()) ?? false
        // A store made before access was given sees no accounts until it is reset.
        eventStore.reset()
        if !(events && reminders) {
            status = "ABBO needs access to Calendar and Reminders: System Settings › Privacy & Security › Calendars and Reminders."
        }
        return events && reminders
    }

    /// When the copy is on but macOS forgot the permission (it does after each new build of the app), asks again.
    func askAgainIfNeeded() async -> Bool {
        guard isEnabled, EKEventStore.authorizationStatus(for: .event) == .notDetermined || EKEventStore.authorizationStatus(for: .reminder) == .notDetermined else { return false }
        let ok = await requestAccess()
        log("asked for access again: \(ok)")
        return ok
    }

    func enable() async -> Bool {
        guard await requestAccess() else { return false }
        isEnabled = true
        return true
    }

    /// Stops copying and removes ABBO's calendar and list from Apple's apps.
    func disable() {
        isEnabled = false
        if hasAccess {
            if let calendar = ownCalendar(for: .event, create: false) { try? eventStore.removeCalendar(calendar, commit: true) }
            if let list = ownCalendar(for: .reminder, create: false) { try? eventStore.removeCalendar(list, commit: true) }
        }
        saveMap([:])
        status = "Stopped. ABBO's calendar and list were removed from Apple's apps."
    }

    // MARK: Sync

    /// Brings Apple's ABBO calendar and list in line with ABBO. Cheap when nothing changed.
    func sync(activities: [Activity], categories: [ActivityCategory], preferences: UserPreferences) {
        log("sync enabled=\(isEnabled) events=\(EKEventStore.authorizationStatus(for: .event).rawValue) reminders=\(EKEventStore.authorizationStatus(for: .reminder).rawValue) items=\(activities.count)")
        guard isEnabled, hasAccess else { return }
        if isSyncing { pending = true; return }
        isSyncing = true
        defer {
            isSyncing = false
            if pending { pending = false; sync(activities: activities, categories: categories, preferences: preferences) }
        }
        eventStore.refreshSourcesIfNecessary()
        guard let calendar = ownCalendar(for: .event, create: true), let list = ownCalendar(for: .reminder, create: true) else {
            status = "Couldn't create the ABBO calendar in Apple Calendar."
            log(status)
            return
        }
        var map = loadMap()
        let categoryByID = Dictionary(categories.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var keep = Set<String>()
        var written = 0
        var failed = 0
        for activity in activities where !activity.isDeleted && activity.status != .cancelled {
            let id = activity.id.uuidString
            keep.insert(id)
            let rules = NotificationPlanner.rules(for: activity, category: activity.categoryID.flatMap { categoryByID[$0] }, preferences: preferences)
            let fingerprint = Self.fingerprint(activity, rules: rules)
            let asEvent = Self.isEvent(activity)
            if let entry = map[id], entry.fingerprint == fingerprint, entry.isEvent == asEvent,
               eventStore.calendarItem(withIdentifier: entry.identifier) != nil {
                continue
            }
            if let entry = map[id] { remove(entry) }
            log("writing \(activity.title)")
            let identifier = asEvent ? writeEvent(activity, rules: rules, in: calendar) : writeReminder(activity, rules: rules, in: list)
            if let identifier {
                map[id] = Entry(identifier: identifier, fingerprint: fingerprint, isEvent: asEvent)
                written += 1
            } else {
                map[id] = nil
                failed += 1
            }
        }
        for (id, entry) in map where !keep.contains(id) {
            remove(entry)
            map[id] = nil
        }
        saveMap(map)
        lastSync = Date()
        log("done: \(map.count) in map, \(written) written, \(failed) failed")
        status = failed == 0 ? "Up to date: \(map.count) items in Apple Calendar and Reminders." : "\(failed) items couldn't be copied."
        _ = written
    }

    // MARK: Writing

    static func isEvent(_ activity: Activity) -> Bool {
        switch activity.kind {
        case .event, .allDayEvent: return true
        case .task: return activity.start != nil && activity.end != nil && activity.isRecurring
        case .reminder, .alarm, .deadline: return false
        }
    }

    private func writeEvent(_ activity: Activity, rules: [AlertRule], in calendar: EKCalendar) -> String? {
        let event = EKEvent(eventStore: eventStore)
        event.calendar = calendar
        event.title = activity.title
        event.url = URL(string: "abbo://activity/\(activity.id.uuidString)")
        event.location = activity.location
        event.notes = [activity.details, activity.notes].compactMap { $0 }.joined(separator: "\n\n").nilIfEmpty
        if activity.kind == .allDayEvent || activity.start == nil {
            guard let day = activity.day ?? activity.start.map({ LocalDate($0, in: activity.timeZone) }) else { return nil }
            event.isAllDay = true
            event.timeZone = nil
            event.startDate = day.startOfDay(in: .current)
            event.endDate = (activity.endDay ?? day).startOfDay(in: .current).addingTimeInterval(43_200)
        } else if let start = activity.start {
            event.timeZone = activity.anchor == .floating ? nil : activity.timeZone
            event.startDate = start
            event.endDate = activity.end.map { max($0, start) } ?? start.addingTimeInterval(3600)
        }
        event.alarms = Self.alarms(rules)
        if let rule = activity.recurrence { event.recurrenceRules = [Self.recurrence(rule)] }
        do {
            try eventStore.save(event, span: .futureEvents, commit: true)
        } catch {
            log("event failed: \(error)")
            return nil
        }
        applyExceptions(activity, to: event)
        return event.calendarItemIdentifier
    }

    /// Removes cancelled occurrences and moves rescheduled ones, as in ABBO.
    private func applyExceptions(_ activity: Activity, to event: EKEvent) {
        guard let rule = activity.recurrence, let calendar = event.calendar else { return }
        // Pauses (holidays, breaks): no occurrences inside them.
        for pause in rule.pauses {
            let window = eventStore.predicateForEvents(withStart: pause.interval.start, end: pause.interval.end, calendars: [calendar])
            for occurrence in eventStore.events(matching: window) where occurrence.calendarItemIdentifier == event.calendarItemIdentifier
                && occurrence.startDate >= pause.interval.start && occurrence.startDate < pause.interval.end {
                try? eventStore.remove(occurrence, span: .thisEvent, commit: true)
            }
        }
        for exception in activity.exceptions {
            let window = eventStore.predicateForEvents(withStart: exception.originalStart.addingTimeInterval(-60),
                                                       end: exception.originalStart.addingTimeInterval(60), calendars: [calendar])
            guard let occurrence = eventStore.events(matching: window).first(where: { $0.calendarItemIdentifier == event.calendarItemIdentifier }) else { continue }
            switch exception.change {
            case .cancelled:
                try? eventStore.remove(occurrence, span: .thisEvent, commit: true)
            case .rescheduled(let start, let end):
                occurrence.startDate = start
                occurrence.endDate = end ?? start.addingTimeInterval(occurrence.endDate.timeIntervalSince(occurrence.startDate))
                try? eventStore.save(occurrence, span: .thisEvent, commit: true)
            }
        }
    }

    private func writeReminder(_ activity: Activity, rules: [AlertRule], in list: EKCalendar) -> String? {
        let reminder = EKReminder(eventStore: eventStore)
        reminder.calendar = list
        reminder.title = activity.title
        reminder.url = URL(string: "abbo://activity/\(activity.id.uuidString)")
        reminder.location = activity.location
        reminder.notes = [activity.details, activity.notes].compactMap { $0 }.joined(separator: "\n\n").nilIfEmpty
        let zone = activity.anchor == .floating ? TimeZone.current : activity.timeZone
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let due = activity.kind == .deadline ? activity.dueDate : activity.start
        if let due {
            var components = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: due)
            components.timeZone = activity.anchor == .floating ? nil : zone
            reminder.dueDateComponents = components
        } else if let day = activity.day {
            reminder.dueDateComponents = DateComponents(year: day.year, month: day.month, day: day.day)
        }
        if activity.kind == .deadline { reminder.priority = 1 }
        reminder.isCompleted = activity.status == .completed
        var alarms = due == nil ? [] : Self.alarms(rules)
        // A reminder or alarm rings at its own time, whatever the general alert setting.
        if let due, activity.kind == .reminder || activity.kind == .alarm, !alarms.contains(where: { $0.relativeOffset == 0 && $0.absoluteDate == nil }) {
            alarms.append(EKAlarm(absoluteDate: due))
        }
        reminder.alarms = alarms
        if let rule = activity.recurrence { reminder.recurrenceRules = [Self.recurrence(rule)] }
        do {
            try eventStore.save(reminder, commit: true)
            return reminder.calendarItemIdentifier
        } catch {
            log("reminder failed: \(error)")
            return nil
        }
    }

    private func remove(_ entry: Entry) {
        guard let item = eventStore.calendarItem(withIdentifier: entry.identifier) else { return }
        if let event = item as? EKEvent {
            try? eventStore.remove(event, span: .futureEvents, commit: true)
        } else if let reminder = item as? EKReminder {
            try? eventStore.remove(reminder, commit: true)
        }
    }

    static func alarms(_ rules: [AlertRule]) -> [EKAlarm] {
        rules.compactMap { rule in
            guard rule.mode != .disabled, rule.mode != .silent else { return nil }
            switch rule.trigger {
            case .minutesBefore(let minutes): return EKAlarm(relativeOffset: TimeInterval(-minutes * 60))
            case .at(let date): return EKAlarm(absoluteDate: date)
            }
        }
    }

    static func recurrence(_ rule: RecurrenceRule) -> EKRecurrenceRule {
        let end = rule.until.map { EKRecurrenceEnd(end: $0) } ?? rule.count.map { EKRecurrenceEnd(occurrenceCount: $0) }
        func day(_ weekday: Int, week: Int = 0) -> EKRecurrenceDayOfWeek? {
            guard let value = EKWeekday(rawValue: weekday) else { return nil }
            return week == 0 ? EKRecurrenceDayOfWeek(value) : EKRecurrenceDayOfWeek(value, weekNumber: week)
        }
        switch rule.frequency {
        case .daily:
            return EKRecurrenceRule(recurrenceWith: .daily, interval: rule.interval, end: end)
        case .weekly:
            let days = rule.weekdays.sorted().compactMap { day($0) }
            return EKRecurrenceRule(recurrenceWith: .weekly, interval: rule.interval, daysOfTheWeek: days.isEmpty ? nil : days,
                                    daysOfTheMonth: nil, monthsOfTheYear: nil, weeksOfTheYear: nil, daysOfTheYear: nil, setPositions: nil, end: end)
        case .monthly:
            if let ordinal = rule.weekdayOrdinal {
                let days = rule.weekdays.sorted().compactMap { day($0, week: ordinal) }
                return EKRecurrenceRule(recurrenceWith: .monthly, interval: rule.interval, daysOfTheWeek: days,
                                        daysOfTheMonth: nil, monthsOfTheYear: nil, weeksOfTheYear: nil, daysOfTheYear: nil, setPositions: nil, end: end)
            }
            return EKRecurrenceRule(recurrenceWith: .monthly, interval: rule.interval, end: end)
        case .yearly:
            return EKRecurrenceRule(recurrenceWith: .yearly, interval: rule.interval, end: end)
        }
    }

    /// Everything that is copied, so an item is rewritten only when one of these changed.
    static func fingerprint(_ activity: Activity, rules: [AlertRule]) -> String {
        var copy = activity
        copy.updatedAt = Date(timeIntervalSince1970: 0)
        copy.version = 0
        copy.createdAt = Date(timeIntervalSince1970: 0)
        // A set has no fixed order, so the days are added sorted instead; otherwise items would be rewritten every time.
        let weekdays = copy.recurrence?.weekdays.sorted() ?? []
        copy.recurrence?.weekdays = []
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        var data = (try? encoder.encode(copy)) ?? Data()
        data.append((try? encoder.encode(rules)) ?? Data())
        data.append(Data(TimeZone.current.identifier.utf8))
        data.append(Data("\(weekdays)".utf8))
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    // MARK: Calendar and list

    private func ownCalendar(for type: EKEntityType, create: Bool) -> EKCalendar? {
        if let existing = eventStore.calendars(for: type).first(where: { $0.title == Self.calendarName && $0.allowsContentModifications }) {
            return existing
        }
        guard create else { return nil }
        // The account Apple already uses for new items first (it can hold this kind), then iCloud, then the Mac.
        let preferred = type == .event ? eventStore.defaultCalendarForNewEvents?.source : eventStore.defaultCalendarForNewReminders()?.source
        let sources = eventStore.sources
        var candidates: [EKSource] = []
        for source in [preferred].compactMap({ $0 }) + sources.filter({ $0.sourceType == .calDAV && $0.title.lowercased().contains("icloud") })
            + sources.filter({ $0.sourceType == .local }) where !candidates.contains(where: { $0.sourceIdentifier == source.sourceIdentifier }) {
            candidates.append(source)
        }
        for source in candidates {
            let calendar = EKCalendar(for: type, eventStore: eventStore)
            calendar.title = Self.calendarName
            calendar.source = source
            calendar.cgColor = CGColor(red: 0.36, green: 0.42, blue: 0.95, alpha: 1)
            do {
                try eventStore.saveCalendar(calendar, commit: true)
                log("created \(type == .event ? "calendar" : "list") in \(source.title)")
                return calendar
            } catch {
                log("can't create \(type == .event ? "calendar" : "list") in \(source.title): \(error.localizedDescription)")
            }
        }
        return nil
    }

    /// Where the ABBO calendar lives, for the settings screen.
    var accountName: String? {
        guard hasAccess else { return nil }
        return ownCalendar(for: .event, create: false)?.source?.title
    }

    /// A short diary of the last copies, in Application Support, for troubleshooting.
    private func log(_ line: String) {
        let url = mapURL.deletingLastPathComponent().appendingPathComponent("ABBO-apple-mirror.log")
        let text = ISO8601DateFormatter().string(from: Date()) + " " + line + "\n"
        if let handle = try? FileHandle(forWritingTo: url) {
            handle.seekToEndOfFile()
            handle.write(Data(text.utf8))
            try? handle.close()
        } else {
            try? Data(text.utf8).write(to: url)
        }
    }

    // MARK: Map between ABBO and Apple items

    struct Entry: Codable {
        var identifier: String
        var fingerprint: String
        var isEvent: Bool
    }

    private var mapURL: URL {
        let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return folder.appendingPathComponent(Self.mapFile)
    }

    private func loadMap() -> [String: Entry] {
        guard let data = try? Data(contentsOf: mapURL) else { return [:] }
        return (try? JSONDecoder().decode([String: Entry].self, from: data)) ?? [:]
    }

    private func saveMap(_ map: [String: Entry]) {
        try? JSONEncoder().encode(map).write(to: mapURL, options: .atomic)
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
