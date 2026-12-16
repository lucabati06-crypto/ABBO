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

/// A class box as measured from a picture, before cleaning.
public struct RawGridBlock: Hashable, Sendable {
    public var title: String
    public var weekday: Int
    public var startMinutes: Double
    public var endMinutes: Double

    public init(title: String, weekday: Int, startMinutes: Double, endMinutes: Double) {
        self.title = title
        self.weekday = weekday
        self.startMinutes = startMinutes
        self.endMinutes = endMinutes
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
            // The sentence describing the timetable itself is not an extra item.
            let titleWords = RuleBasedParser.fold(command.title)
            if ["classi", "lezioni", "classes", "corsi", "orario", "schedule", "clases", "queste", "these"].contains(where: { titleWords.contains($0) }) { continue }
            if command.title.split(separator: " ").count > 5 { continue }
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

    /// Cleans what was read from a picture: removes OCR junk from course codes, lets the same course on different days
    /// agree on one spelling, snaps starts to the quarter hour and durations to 5 minutes.
    nonisolated public static func tidy(_ blocks: [RawGridBlock]) -> [ScheduleGridEntry] {
        var cleaned = blocks.map { block -> RawGridBlock in
            var copy = block
            copy.title = cleanCode(block.title)
            return copy
        }.filter { $0.title.count >= 3 && $0.endMinutes > $0.startMinutes }

        // Same time slot and nearly the same code: take the most common spelling.
        for i in cleaned.indices {
            let similar = cleaned.filter {
                abs($0.startMinutes - cleaned[i].startMinutes) < 10 && abs($0.endMinutes - cleaned[i].endMinutes) < 10
                    && editDistance($0.title, cleaned[i].title) <= 3
            }
            let counts = Dictionary(grouping: similar.map(\.title), by: { $0 }).mapValues(\.count)
            if let best = counts.max(by: { ($0.value, -$0.key.count) < ($1.value, -$1.key.count) }) { cleaned[i].title = best.key }
        }

        return cleaned.map { block in
            let start = Int((block.startMinutes / 15).rounded()) * 15
            let duration = max(15, Int(((block.endMinutes - block.startMinutes) / 5).rounded()) * 5)
            let end = min(24 * 60 - 1, start + duration)
            return ScheduleGridEntry(title: block.title, weekday: block.weekday,
                                     start: .init(hour: start / 60, minute: start % 60), end: .init(hour: end / 60, minute: end % 60))
        }
    }

    /// Keeps letters, digits and dashes (ASCII only), as course codes like "ACCT-B203-002" are written.
    nonisolated static func cleanCode(_ text: String) -> String {
        var result = String(text.unicodeScalars.filter { $0.isASCII && (CharacterSet.alphanumerics.contains($0) || $0 == "-") }.map(Character.init))
        while result.hasSuffix("-") { result.removeLast() }
        while result.hasPrefix("-") { result.removeFirst() }
        return result
    }

    nonisolated static func editDistance(_ a: String, _ b: String) -> Int {
        let x = Array(a), y = Array(b)
        if x.isEmpty { return y.count }
        if y.isEmpty { return x.count }
        var previous = Array(0...y.count)
        for i in 1...x.count {
            var current = [i] + Array(repeating: 0, count: y.count)
            for j in 1...y.count {
                current[j] = min(previous[j] + 1, current[j - 1] + 1, previous[j - 1] + (x[i - 1] == y[j - 1] ? 0 : 1))
            }
            previous = current
        }
        return previous[y.count]
    }

    /// A weekly series starting on the first matching weekday on or after `from`, in `zone`.
    public static func recurring(title: String, kind: ActivityKind, weekdays: Set<Int>, start: LocalCommand.TimeOfDay,
                                 end: LocalCommand.TimeOfDay?, from: LocalDate, until: LocalDate?, zone: TimeZone,
                                 categoryID: UUID?, source: ActivitySource,
                                 frequency: RecurrenceRule.Frequency = .weekly, interval: Int = 1, weekdayOrdinal: Int? = nil) -> Activity {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        func instant(_ day: LocalDate, _ time: LocalCommand.TimeOfDay) -> Date {
            calendar.date(from: DateComponents(year: day.year, month: day.month, day: day.day, hour: time.hour, minute: time.minute))!
        }
        var day = from
        if frequency == .weekly {
            for _ in 0..<7 {
                let weekday = calendar.component(.weekday, from: instant(day, .init(hour: 12, minute: 0)))
                if weekdays.contains(weekday) { break }
                day = day.adding(days: 1)
            }
        } else if frequency == .monthly, let ordinal = weekdayOrdinal {
            // First day from `from` that is, say, the first Thursday of its month.
            for _ in 0..<70 {
                let noon = instant(day, .init(hour: 12, minute: 0))
                if weekdays.contains(calendar.component(.weekday, from: noon)), RecurrenceRule.isOrdinal(ordinal, noon, calendar: calendar) { break }
                day = day.adding(days: 1)
            }
        }
        let begin = instant(day, start)
        var finish = end.map { instant(day, $0) }
        if let f = finish, f <= begin { finish = f.addingTimeInterval(86_400) }
        let rule = RecurrenceRule(frequency: frequency, interval: interval,
                                  weekdays: frequency == .weekly || weekdayOrdinal != nil ? weekdays : [],
                                  until: until.map { instant($0, .init(hour: 23, minute: 59)) }, weekdayOrdinal: weekdayOrdinal)
        return Activity(title: title, kind: kind, start: begin, end: kind == .reminder || kind == .alarm ? nil : finish,
                        timeZoneID: zone.identifier, anchor: .fixedZone, categoryID: categoryID, recurrence: rule, source: source)
    }
}
