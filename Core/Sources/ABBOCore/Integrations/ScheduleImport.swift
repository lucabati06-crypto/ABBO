import Foundation

/// One class block read from a weekly timetable picture.
public struct ScheduleGridEntry: Hashable, Sendable {
    public var title: String
    /// 1 = Sunday … 7 = Saturday.
    public var weekday: Int
    public var start: LocalCommand.TimeOfDay
    public var end: LocalCommand.TimeOfDay

    public init(title: String, weekday: Int, start: LocalCommand.TimeOfDay, end: LocalCommand.TimeOfDay) {
        self.title = title
        self.weekday = weekday
        self.start = start
        self.end = end
    }
}

public struct ScheduleImportResult: Sendable {
    public var proposal: ImportProposal
    /// Extra things mentioned in the message that still need information, such as tennis without days.
    public var needsDays: [LocalCommand]
    public var zoneID: String
    public var from: LocalDate
    public var until: LocalDate?
    /// "it", "en" or "es", from the message.
    public var language: String
}

/// Turns a weekly timetable plus the user's message ("from 18 January to 8 May, New Orleans time, also tennis…")
/// into an editable import preview. Nothing is saved here.
@MainActor
public enum ScheduleImport {
    public static func build(entries: [ScheduleGridEntry], message: String, now: Date, defaultZone: TimeZone,
                             categories: [ActivityCategory], engine: CalendarEngine, fallbackLanguage: String = "en") -> ScheduleImportResult {
        let whole = RuleBasedParser.parse(message, now: now, timeZone: defaultZone, categories: categories, fallbackLanguage: fallbackLanguage)
        let zone = whole.timeZoneID.flatMap(TimeZone.init(identifier:)) ?? defaultZone
        let today = LocalDate(now, in: zone)
        let from = whole.allDates.first ?? today
        let until = whole.allDates.count >= 2 ? whole.allDates.last : nil
        let university = categories.first { $0.name == "University" }?.id

        // Same course at the same time on several days becomes one weekly series.
        struct Key: Hashable { var title: String; var start: LocalCommand.TimeOfDay; var end: LocalCommand.TimeOfDay }
        var groups: [Key: Set<Int>] = [:]
        var order: [Key] = []
        for entry in entries {
            let key = Key(title: entry.title, start: entry.start, end: entry.end)
            if groups[key] == nil { order.append(key) }
            groups[key, default: []].insert(entry.weekday)
        }
        var candidates: [ImportCandidate] = order.map { key in
            let activity = recurring(title: key.title, kind: .event, weekdays: groups[key]!, start: key.start, end: key.end,
                                     from: from, until: until, zone: zone, categoryID: university, source: .fileImport)
            var candidate = ImportCandidate(activity: activity, uncertain: true, note: "Times read from the picture: please check them.")
            candidate.include = true
            return candidate
        }

        // Other items written in the message, one clause at a time.
        var needsDays: [LocalCommand] = []
        let clauses = message.components(separatedBy: CharacterSet(charactersIn: ";.\n"))
        for clause in clauses {
            var command = RuleBasedParser.parse(clause, now: now, timeZone: zone, categories: categories)
            guard command.time != nil, !command.title.isEmpty, command.action == .create || command.action == .tooComplex else { continue }
            command.timeZoneID = command.timeZoneID ?? zone.identifier
            if command.weekdays.isEmpty {
                needsDays.append(command)
                continue
            }
            let start = command.time!
            let end = command.endTime ?? LocalCommand.TimeOfDay(hour: min(23, start.hour + (command.durationMinutes ?? 60) / 60), minute: start.minute)
            let category = categories.first { $0.name == command.categoryName }?.id
            let activity = recurring(title: command.title, kind: command.kind ?? .event, weekdays: command.weekdays, start: start, end: end,
                                     from: command.repeatFrom ?? from, until: command.repeatUntil ?? until, zone: zone, categoryID: category, source: .assistant)
            candidates.append(ImportCandidate(activity: activity))
        }

        let proposal = ImportProposal(candidates: ImportPlanner.annotate(candidates, engine: engine))
        return ScheduleImportResult(proposal: proposal, needsDays: needsDays, zoneID: zone.identifier, from: from, until: until, language: whole.language)
    }

    /// A weekly series starting on the first matching weekday on or after `from`, in `zone`.
    public static func recurring(title: String, kind: ActivityKind, weekdays: Set<Int>, start: LocalCommand.TimeOfDay,
                                 end: LocalCommand.TimeOfDay?, from: LocalDate, until: LocalDate?, zone: TimeZone,
                                 categoryID: UUID?, source: ActivitySource) -> Activity {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        func instant(_ day: LocalDate, _ time: LocalCommand.TimeOfDay) -> Date {
            calendar.date(from: DateComponents(year: day.year, month: day.month, day: day.day, hour: time.hour, minute: time.minute))!
        }
        var day = from
        for _ in 0..<7 {
            let weekday = calendar.component(.weekday, from: instant(day, .init(hour: 12, minute: 0)))
            if weekdays.contains(weekday) { break }
            day = day.adding(days: 1)
        }
        let begin = instant(day, start)
        var finish = end.map { instant(day, $0) }
        if let f = finish, f <= begin { finish = f.addingTimeInterval(86_400) }
        let rule = RecurrenceRule(frequency: .weekly, weekdays: weekdays,
                                  until: until.map { instant($0, .init(hour: 23, minute: 59)) })
        return Activity(title: title, kind: kind, start: begin, end: kind == .reminder || kind == .alarm ? nil : finish,
                        timeZoneID: zone.identifier, anchor: .fixedZone, categoryID: categoryID, recurrence: rule, source: source)
    }
}
