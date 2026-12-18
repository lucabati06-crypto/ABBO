import Foundation

/// Carries out a `LocalCommand` through the calendar engine, with the same safety rules as the AI path:
/// it reports only what was actually saved, never moves other items on overlap, and asks before saving an overlap.
@MainActor
public final class LocalAssistant {
    public let engine: CalendarEngine
    private let now: () -> Date
    /// A request waiting for more information (a time) or for the user's yes (an overlap).
    private var pending: LocalCommand?
    private var pendingNeedsConfirmation = false
    /// Time zone and date range of the last timetable import, reused for follow-ups like "tennis Monday and Wednesday 6 to 9".
    private var scheduleContext: (zoneID: String, from: LocalDate, until: LocalDate?)?

    public func rememberSchedule(zoneID: String, from: LocalDate, until: LocalDate?) {
        scheduleContext = (zoneID, from, until)
    }

    public init(engine: CalendarEngine, now: @escaping () -> Date = Date.init) {
        self.engine = engine
        self.now = now
    }

    public func handle(_ incoming: LocalCommand, messageID: UUID) -> AssistantReply {
        var command = incoming
        let t = Phrases(language: command.language)

        if let waiting = pending {
            if pendingNeedsConfirmation {
                pending = nil
                pendingNeedsConfirmation = false
                if command.action == .confirm { return execute(waiting, messageID: messageID, allowOverlaps: true) }
                // "annulla" while ABBO is asking about an overlap means "don't save it", not "undo my last change".
                if command.action == .decline || command.action == .undo { return reply(t.okNothing) }
            } else if command.action == .unknown || (command.action == .create && command.title.isEmpty) {
                var merged = waiting
                merged.date = command.date ?? merged.date
                merged.time = command.time ?? merged.time
                merged.endTime = command.endTime ?? merged.endTime
                merged.durationMinutes = command.durationMinutes ?? merged.durationMinutes
                merged.newDate = command.newDate ?? merged.newDate
                merged.newTime = command.newTime ?? merged.newTime
                if command.action == .decline { pending = nil; return reply(t.okNothing) }
                command = merged
                pending = nil
            } else {
                pending = nil
            }
        }

        if command.action == .create, !command.weekdays.isEmpty, let context = scheduleContext {
            command.timeZoneID = command.timeZoneID ?? context.zoneID
            if command.repeatUntil == nil { command.repeatFrom = command.repeatFrom ?? context.from; command.repeatUntil = context.until }
        }

        switch command.action {
        case .confirm, .decline:
            return reply(t.nothingPending)
        case .unknown:
            return reply(t.help)
        case .tooComplex:
            return reply(t.tooComplex)
        default:
            return execute(command, messageID: messageID, allowOverlaps: false)
        }
    }

    /// Several requests in one message ("cancella il dentista e metti palestra venerdì alle 15"), carried out in order.
    /// Stops at the first one that needs an answer, so the question is never lost among other replies.
    public func handleAll(_ commands: [LocalCommand], messageID: UUID) -> AssistantReply {
        guard commands.count > 1 else { return handle(commands.first ?? LocalCommand(), messageID: messageID) }
        var texts: [String] = []
        var batches: [UUID] = []
        var isError = false
        for (index, command) in commands.enumerated() {
            let id = AssistantService.stableID("part|\(messageID.uuidString)|\(index)")
            let result = handle(command, messageID: id)
            texts.append(result.text)
            batches += result.batchIDs
            isError = isError || result.isError
            if pending != nil {
                if index + 1 < commands.count { texts.append(Phrases(language: command.language).restWaits) }
                break
            }
        }
        return AssistantReply(text: texts.joined(separator: "\n"), batchIDs: batches, isError: isError)
    }

    // MARK: Execution

    private func execute(_ command: LocalCommand, messageID: UUID, allowOverlaps: Bool) -> AssistantReply {
        let t = Phrases(language: command.language)
        let requestID = AssistantService.stableID("local|\(messageID.uuidString)|\(command.action.rawValue)|\(allowOverlaps)")
        switch command.action {
        case .create: return create(command, requestID: requestID, allowOverlaps: allowOverlaps, t: t)
        case .move: return move(command, requestID: requestID, allowOverlaps: allowOverlaps, t: t)
        case .delete: return delete(command, requestID: requestID, t: t)
        case .complete: return complete(command, requestID: requestID, t: t)
        case .list: return list(command, t: t)
        case .undo: return undoLast(requestID: requestID, t: t)
        default: return reply(t.help)
        }
    }

    private var zoneOverride: TimeZone?
    private var zone: TimeZone { zoneOverride ?? engine.preferences.timeZone }

    private func instant(_ day: LocalDate, _ time: LocalCommand.TimeOfDay) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        return calendar.date(from: DateComponents(year: day.year, month: day.month, day: day.day, hour: time.hour, minute: time.minute)) ?? now()
    }

    private func create(_ command: LocalCommand, requestID: UUID, allowOverlaps: Bool, t: Phrases) -> AssistantReply {
        let prefs = engine.preferences
        zoneOverride = command.timeZoneID.flatMap(TimeZone.init(identifier:))
        defer { zoneOverride = nil }
        let category = engine.store.categories(includeDeleted: false).first { $0.name == command.categoryName }
        var kind = command.kind ?? .event
        let today = LocalDate(now(), in: zone)
        let title = command.title.isEmpty ? (category?.name ?? t.defaultTitle(kind)) : command.title

        if kind == .event, command.time == nil, command.date == nil {
            pending = command
            return reply(t.askWhen(title))
        }
        if (kind == .event || kind == .reminder || kind == .alarm), command.time == nil {
            if kind == .event, command.durationMinutes == nil, command.date != nil {
                pending = command
                return reply(t.askTime(title))
            }
            if kind != .event { pending = command; return reply(t.askTime(title)) }
        }
        if kind == .task, command.time != nil, command.date == nil, command.durationMinutes == nil, !command.repeats { kind = .reminder }
        var note = ""

        var activity = Activity(title: title, kind: kind, timeZoneID: zone.identifier, categoryID: category?.id, source: .assistant)
        if command.repeats, let time = command.time, kind != .allDayEvent, kind != .deadline {
            var end = command.endTime
            if end == nil, kind == .event || kind == .task {
                let total = time.hour * 60 + time.minute + (command.durationMinutes ?? 60)
                end = .init(hour: min(23, total / 60), minute: total >= 24 * 60 ? 59 : total % 60)
                if command.durationMinutes == nil { note = t.assumedHour }
            }
            var from = command.repeatFrom ?? command.date ?? today
            if command.rhythm == .monthly, let n = command.monthDay, command.repeatFrom == nil {
                for _ in 0..<62 where from.day != n { from = from.adding(days: 1) }
            }
            if command.repeatFrom == nil, from == today, instant(today, time) <= now() { from = today.adding(days: 1) }
            let frequency: RecurrenceRule.Frequency = command.rhythm == .monthly ? .monthly : command.rhythm == .daily ? .daily : .weekly
            let series = ScheduleImport.recurring(title: title, kind: kind == .task ? .event : kind, weekdays: command.weekdays, start: time, end: end,
                                                  from: from, until: command.repeatUntil, zone: zone,
                                                  categoryID: category?.id, source: .assistant,
                                                  frequency: frequency, interval: command.repeatInterval, weekdayOrdinal: command.monthOrdinal)
            activity = series
            // "Tennis da lunedì a venerdì …" when a Tennis series already exists: change that series instead of adding a second one.
            if let existing = engine.store.activities(includeDeleted: false).first(where: {
                $0.isRecurring && RuleBasedParser.fold($0.title) == RuleBasedParser.fold(title) && $0.kind == series.kind
            }) {
                let outcome = engine.update(existing.id, actor: .assistant, requestID: requestID, allowOverlaps: allowOverlaps) { item in
                    item.recurrence = series.recurrence
                    item.start = series.start
                    item.end = series.end
                    item.timeZoneID = series.timeZoneID
                    item.anchor = series.anchor
                    if let id = category?.id { item.categoryID = id }
                }
                if case .conflicts(let list) = outcome {
                    pending = command
                    pendingNeedsConfirmation = true
                    return reply(t.overlap(names(list)))
                }
                var text = t.seriesUpdated(describe(series, t: t)) + t.repeats(series.recurrence!, until: command.repeatUntil.map { describeDay($0, time: nil, t: t) })
                if series.timeZoneID != prefs.timeZoneID { text += t.zoneNote(series.timeZoneID) }
                return report(outcome, t: t, success: text)
            }
        }
        let day = command.date ?? today
        if !activity.isRecurring {
        switch kind {
        case .event:
            guard let time = command.time else { pending = command; return reply(t.askTime(title)) }
            var start = instant(day, time)
            if command.date == nil, start < now() { start = instant(today.adding(days: 1), time) }
            activity.start = start
            if let end = command.endTime {
                var endDate = instant(day, end)
                if endDate <= start { endDate = endDate.addingTimeInterval(86_400) }
                activity.end = endDate
            } else {
                let minutes = command.durationMinutes ?? 60
                activity.end = start.addingTimeInterval(TimeInterval(minutes * 60))
                if command.durationMinutes == nil { note = t.assumedHour }
            }
        case .reminder, .alarm:
            guard let time = command.time else { pending = command; return reply(t.askTime(title)) }
            var start = instant(day, time)
            if command.date == nil, start < now() { start = instant(today.adding(days: 1), time) }
            activity.start = start
        case .allDayEvent:
            activity.day = day
            if command.allDates.count == 2, command.allDates[0] == day, command.allDates[1] > day { activity.endDay = command.allDates[1] }
        case .task:
            if let time = command.time {
                activity.start = instant(day, time)
                activity.end = activity.start!.addingTimeInterval(TimeInterval((command.durationMinutes ?? 60) * 60))
            } else {
                activity.day = day
            }
        case .deadline:
            activity.dueDate = instant(day, command.time ?? .init(hour: 23, minute: 59))
            activity.day = day
        }
        }
        if let minutes = command.reminderMinutesBefore {
            activity.alerts = AlertOverride(rules: [AlertRule(trigger: .minutesBefore(minutes), mode: kind == .alarm ? .persistentAlarm : .sound)])
        }

        let outcome = engine.create(activity, actor: .assistant, requestID: requestID, allowOverlaps: allowOverlaps)
        if case .conflicts(let list) = outcome {
            pending = command
            pendingNeedsConfirmation = true
            return reply(t.overlap(names(list)))
        }
        var extra = note
        if let rule = activity.recurrence { extra = t.repeats(rule, until: command.repeatUntil.map { describeDay($0, time: nil, t: t) }) + extra }
        if activity.timeZoneID != prefs.timeZoneID { extra += t.zoneNote(activity.timeZoneID) }
        return report(outcome, t: t, success: t.created(describe(activity, t: t)) + extra)
    }

    private func move(_ command: LocalCommand, requestID: UUID, allowOverlaps: Bool, t: Phrases) -> AssistantReply {
        guard let occurrence = find(command.target, on: command.date, at: command.time, timedOnly: false) else {
            return reply(t.notFound(command.target))
        }
        let activity = occurrence.activity
        guard command.newDate != nil || command.newTime != nil else {
            pending = command
            return reply(t.askNewTime(activity.title))
        }
        guard let oldStart = occurrence.start else {
            // Untimed task: change its day, or give it a time.
            let day = command.newDate ?? activity.day ?? LocalDate(now(), in: zone)
            let outcome = engine.update(activity.id, actor: .assistant, requestID: requestID, allowOverlaps: allowOverlaps) { item in
                if let time = command.newTime {
                    item.start = self.instant(day, time)
                    item.end = item.start!.addingTimeInterval(TimeInterval((command.durationMinutes ?? 60) * 60))
                    item.day = nil
                } else {
                    item.day = day
                }
            }
            if case .conflicts(let list) = outcome { pending = command; pendingNeedsConfirmation = true; return reply(t.overlap(names(list))) }
            return report(outcome, t: t, success: t.moved(activity.title, describeDay(day, time: command.newTime, t: t)))
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let oldDay = LocalDate(oldStart, in: zone)
        let oldTime = LocalCommand.TimeOfDay(hour: calendar.component(.hour, from: oldStart), minute: calendar.component(.minute, from: oldStart))
        let newStart = instant(command.newDate ?? oldDay, command.newTime ?? oldTime)
        let duration = (occurrence.end ?? oldStart).timeIntervalSince(oldStart)
        var newEnd: Date? = occurrence.end == nil ? nil : newStart.addingTimeInterval(duration)
        if let end = command.endTime { newEnd = instant(command.newDate ?? oldDay, end) }
        if let minutes = command.durationMinutes { newEnd = newStart.addingTimeInterval(TimeInterval(minutes * 60)) }

        let outcome: OperationOutcome
        if activity.isRecurring, let original = occurrence.originalStart {
            outcome = engine.rescheduleOccurrence(seriesID: activity.id, originalStart: original, newStart: newStart, newEnd: newEnd,
                                                  actor: .assistant, requestID: requestID, allowOverlaps: allowOverlaps)
        } else {
            outcome = engine.move(activity.id, toStart: newStart, newEnd: .some(newEnd), actor: .assistant, requestID: requestID, allowOverlaps: allowOverlaps)
        }
        if case .conflicts(let list) = outcome {
            pending = command
            pendingNeedsConfirmation = true
            return reply(t.overlap(names(list)))
        }
        let suffix = activity.isRecurring ? t.onlyThisOne : ""
        return report(outcome, t: t, success: t.moved(activity.title, describeInstant(newStart, t: t)) + suffix)
    }

    private func delete(_ command: LocalCommand, requestID: UUID, t: Phrases) -> AssistantReply {
        guard let occurrence = find(command.target, on: command.date, at: command.time, timedOnly: false) else {
            return reply(t.notFound(command.target))
        }
        let activity = occurrence.activity
        if activity.isRecurring, !command.wholeSeries, let original = occurrence.originalStart {
            let outcome = engine.cancelOccurrence(seriesID: activity.id, originalStart: original, actor: .assistant, requestID: requestID)
            return report(outcome, t: t, success: t.deletedOne(activity.title, describeInstant(occurrence.start ?? original, t: t)))
        }
        let outcome = engine.delete(activity.id, actor: .assistant, requestID: requestID)
        return report(outcome, t: t, success: t.deleted(activity.title))
    }

    private func complete(_ command: LocalCommand, requestID: UUID, t: Phrases) -> AssistantReply {
        let words = RuleBasedParser.fold(command.target).split(separator: " ").map(String.init)
        let candidates = engine.overdueTasks().map(\.activity)
            + upcoming(days: 14).map(\.activity).filter { $0.kind.canBeOverdue }
        let match = candidates.first { item in
            item.status == .scheduled && (words.isEmpty || words.allSatisfy { RuleBasedParser.fold(item.title).contains($0) })
        }
        guard let task = match else { return reply(t.notFound(command.target)) }
        return report(engine.setCompleted(task.id, true, actor: .assistant, requestID: requestID), t: t, success: t.completed(task.title))
    }

    private func list(_ command: LocalCommand, t: Phrases) -> AssistantReply {
        if !command.target.isEmpty {
            // "Quando ho il dentista?"
            guard let found = find(command.target, on: nil, at: nil, timedOnly: false) else { return reply(t.notFound(command.target)) }
            let when = found.start.map { describeInstant($0, t: t) } ?? found.activity.day.map { describeDay($0, time: nil, t: t) } ?? ""
            return reply("\(found.activity.title): \(when)")
        }
        let day = command.date ?? LocalDate(now(), in: zone)
        let start = day.startOfDay(in: zone)
        let end = day.adding(days: command.listDays).startOfDay(in: zone)
        let items = engine.occurrences(in: DateInterval(start: start, end: end))
            .filter { $0.activity.status != .cancelled }
            .sorted { ($0.start ?? start) < ($1.start ?? start) }
        let header = command.listDays > 1 ? t.weekHeader : t.dayHeader(describeDay(day, time: nil, t: t))
        guard !items.isEmpty else { return reply(header + "\n" + t.nothingPlanned) }
        let lines = items.map { occurrence -> String in
            let a = occurrence.activity
            let done = a.status == .completed ? " ✓" : ""
            guard let s = occurrence.start else { return "• \(a.title)\(done)" }
            let dayPart = command.listDays > 1 ? "\(t.weekdayShort(s, zone: zone)) " : ""
            let endPart = occurrence.end.map { $0 > s ? "–\(t.clock($0, zone: zone))" : "" } ?? ""
            return "• \(dayPart)\(t.clock(s, zone: zone))\(endPart) \(a.title)\(done)"
        }
        return reply(header + "\n" + lines.joined(separator: "\n"))
    }

    private func undoLast(requestID: UUID, t: Phrases) -> AssistantReply {
        let last = engine.store.history()
            .filter { $0.actor == .assistant && $0.undoneBy == nil && $0.reverts == nil && $0.activityID != nil }
            .max { $0.timestamp < $1.timestamp }
        guard let entry = last else { return reply(t.nothingToUndo) }
        let outcome = engine.undo(batchID: entry.batchID, actor: .user, requestID: requestID)
        return report(outcome, t: t, success: t.undone((entry.after ?? entry.before)?.title ?? ""))
    }

    // MARK: Finding items

    private func upcoming(days: Int) -> [Occurrence] {
        let start = now().addingTimeInterval(-86_400)
        return engine.occurrences(in: DateInterval(start: start, end: start.addingTimeInterval(TimeInterval(days) * 86_400)))
    }

    private func find(_ target: String, on day: LocalDate?, at time: LocalCommand.TimeOfDay?, timedOnly: Bool) -> Occurrence? {
        let words = RuleBasedParser.fold(target).split(separator: " ").map(String.init).filter { !RuleBasedParser.stopwords.contains($0) }
        guard !words.isEmpty else { return nil }
        let categories = engine.store.categories(includeDeleted: false)
        let all = upcoming(days: 90).filter { occurrence in
            let a = occurrence.activity
            let haystack = RuleBasedParser.fold(a.title + " " + (categories.first { $0.id == a.categoryID }?.name ?? ""))
            let keywordCategory = words.compactMap { RuleBasedParser.categoryKeywords[$0] }
            // Plurals still match: "lezioni" finds "Lezione", "cene" finds "Cena".
            func has(_ w: String) -> Bool { haystack.contains(w) || (w.count >= 5 && haystack.contains(String(w.dropLast()))) }
            // "palestra" finds an item in the Gym category, but "cena di Lollo e Fede" must not find "Cena con Marco".
            let otherWordsMatch = words.allSatisfy { RuleBasedParser.categoryKeywords[$0] != nil || has($0) }
            return words.allSatisfy { has($0) }
                || (otherWordsMatch && !keywordCategory.isEmpty && keywordCategory.contains(categories.first { $0.id == a.categoryID }?.name ?? "-"))
        }
        let current = now().addingTimeInterval(-3600)
        func onDay(_ o: Occurrence) -> Bool {
            guard let day else { return true }
            if let s = o.start { return LocalDate(s, in: zone) == day }
            return o.activity.day == day
        }
        let preferred = all.filter(onDay)
        let pool = preferred.isEmpty ? all : preferred
        return pool.filter { ($0.start ?? current) >= current }.min { ($0.start ?? .distantFuture) < ($1.start ?? .distantFuture) }
            ?? pool.first
    }

    // MARK: Replies

    private func names(_ conflicts: [Conflict]) -> String {
        Array(Set(conflicts.map(\.existing.activity.title))).sorted().joined(separator: ", ")
    }

    private func report(_ outcome: OperationOutcome, t: Phrases, success: String) -> AssistantReply {
        switch outcome {
        case .completed(let receipt): return AssistantReply(text: success, batchIDs: [receipt.batchID], isError: false)
        case .alreadyApplied(let receipt): return AssistantReply(text: t.alreadyDone, batchIDs: [receipt.batchID], isError: false)
        case .noChangeNeeded(let reason, _): return reply(t.noChange(reason))
        case .conflicts(let list): return reply(t.overlap(names(list)))
        case .invalid(let issue): return AssistantReply(text: t.invalid("\(issue)"), batchIDs: [], isError: true)
        case .notFound: return AssistantReply(text: t.notFound(""), batchIDs: [], isError: true)
        case .stale(let current): return AssistantReply(text: t.stale(current.title), batchIDs: [], isError: true)
        case .failed(let message): return AssistantReply(text: t.failed(message), batchIDs: [], isError: true)
        }
    }

    private func reply(_ text: String) -> AssistantReply { AssistantReply(text: text, batchIDs: [], isError: false) }

    private func describe(_ activity: Activity, t: Phrases) -> String {
        if let start = activity.start {
            var text = "\"\(activity.title)\" \(describeInstant(start, t: t))"
            if let end = activity.end, end > start { text += "–\(t.clock(end, zone: zone))" }
            return text
        }
        if let due = activity.dueDate { return "\"\(activity.title)\" \(t.due) \(describeInstant(due, t: t))" }
        if let day = activity.day { return "\"\(activity.title)\" \(describeDay(day, time: nil, t: t))" }
        return "\"\(activity.title)\""
    }

    private func describeInstant(_ date: Date, t: Phrases) -> String {
        describeDay(LocalDate(date, in: zone), time: nil, t: t) + " \(t.at) " + t.clock(date, zone: zone)
    }

    private func describeDay(_ day: LocalDate, time: LocalCommand.TimeOfDay?, t: Phrases) -> String {
        let today = LocalDate(now(), in: zone)
        var text: String
        if day == today { text = t.today }
        else if day == today.adding(days: 1) { text = t.tomorrow }
        else { text = t.dayName(day.startOfDay(in: zone).addingTimeInterval(43_200), zone: zone) }
        if let time { text += " \(t.at) " + String(format: "%02d:%02d", time.hour, time.minute) }
        return text
    }
}

/// Reply texts for the free chat, in Italian, English and Spanish.
struct Phrases {
    let language: String
    private func pick(_ it: String, _ en: String, _ es: String) -> String { language == "it" ? it : language == "es" ? es : en }

    var today: String { pick("oggi", "today", "hoy") }
    var tomorrow: String { pick("domani", "tomorrow", "mañana") }
    var at: String { pick("alle", "at", "a las") }
    var due: String { pick("con scadenza", "due", "vence") }
    var okNothing: String { pick("Va bene, non ho cambiato niente.", "OK, I haven't changed anything.", "Vale, no he cambiado nada.") }
    var nothingPending: String { pick("Non c'è nessuna richiesta in sospeso.", "There's nothing waiting for confirmation.", "No hay nada pendiente.") }
    var assumedHour: String { pick(" Ho messo 1 ora di durata: dimmi se va cambiata.", " I set it to 1 hour; tell me if it should be different.", " Le puse 1 hora; dime si hay que cambiarlo.") }
    var onlyThisOne: String { pick(" (solo questa volta, la serie resta uguale)", " (only this time; the series stays the same)", " (solo esta vez)") }
    var nothingPlanned: String { pick("Niente in programma.", "Nothing planned.", "Nada previsto.") }
    var weekHeader: String { pick("Nei prossimi 7 giorni:", "In the next 7 days:", "En los próximos 7 días:") }
    var nothingToUndo: String { pick("Non trovo nessuna modifica fatta dalla chat da annullare.", "I can't find a chat change to undo.", "No encuentro cambios del chat para deshacer.") }
    var alreadyDone: String { pick("Questa richiesta era già stata eseguita, non l'ho ripetuta.", "That request was already done; I didn't repeat it.", "Esa petición ya estaba hecha.") }

    func weekly(_ until: String?) -> String {
        let end = until.map { pick(" fino a \($0)", " until \($0)", " hasta \($0)") } ?? ""
        return pick(" Si ripete ogni settimana\(end).", " It repeats every week\(end).", " Se repite cada semana\(end).")
    }

    func seriesUpdated(_ what: String) -> String {
        pick("Fatto: ho aggiornato la serie che c'era già, invece di crearne un'altra: \(what).",
             "Done: I updated the existing series instead of adding a second one: \(what).",
             "Hecho: actualicé la serie que ya existía en vez de crear otra: \(what).")
    }

    /// "Si ripete ogni settimana il lunedì, martedì…", "ogni 2 settimane", "il primo giovedì di ogni mese".
    func repeats(_ rule: RecurrenceRule, until: String?) -> String {
        let end = until.map { pick(" fino a \($0)", " until \($0)", " hasta \($0)") } ?? ""
        let names: [Int: (String, String, String)] = [2: ("lunedì", "Monday", "lunes"), 3: ("martedì", "Tuesday", "martes"), 4: ("mercoledì", "Wednesday", "miércoles"),
                                                      5: ("giovedì", "Thursday", "jueves"), 6: ("venerdì", "Friday", "viernes"), 7: ("sabato", "Saturday", "sábado"), 1: ("domenica", "Sunday", "domingo")]
        let order = [2, 3, 4, 5, 6, 7, 1].filter { rule.weekdays.contains($0) }
        let days = order.map { n in pick(names[n]!.0, names[n]!.1, names[n]!.2) }.joined(separator: ", ")
        let n = rule.interval
        switch rule.frequency {
        case .daily:
            return n == 1 ? pick(" Si ripete ogni giorno\(end).", " It repeats every day\(end).", " Se repite cada día\(end).")
                : pick(" Si ripete ogni \(n) giorni\(end).", " It repeats every \(n) days\(end).", " Se repite cada \(n) días\(end).")
        case .weekly:
            if rule.weekdays.count == 7, n == 1 { return pick(" Si ripete ogni giorno\(end).", " It repeats every day\(end).", " Se repite cada día\(end).") }
            let on = days.isEmpty ? "" : pick(" (\(days))", " (\(days))", " (\(days))")
            return n == 1 ? pick(" Si ripete ogni settimana\(on)\(end).", " It repeats every week\(on)\(end).", " Se repite cada semana\(on)\(end).")
                : pick(" Si ripete ogni \(n) settimane\(on)\(end).", " It repeats every \(n) weeks\(on)\(end).", " Se repite cada \(n) semanas\(on)\(end).")
        case .monthly:
            let every = n == 1 ? pick("ogni mese", "every month", "cada mes") : pick("ogni \(n) mesi", "every \(n) months", "cada \(n) meses")
            if let o = rule.weekdayOrdinal {
                let ordinal = o < 0 ? pick("l'ultimo", "the last", "el último") : [1: pick("il primo", "the first", "el primer"), 2: pick("il secondo", "the second", "el segundo"),
                                                                                   3: pick("il terzo", "the third", "el tercer"), 4: pick("il quarto", "the fourth", "el cuarto")][o] ?? ""
                return pick(" Si ripete \(ordinal) \(days) di \(every)\(end).", " It repeats on \(ordinal) \(days) of \(every)\(end).", " Se repite \(ordinal) \(days) de \(every)\(end).")
            }
            return pick(" Si ripete \(every), lo stesso giorno\(end).", " It repeats \(every) on the same day\(end).", " Se repite \(every), el mismo día\(end).")
        case .yearly:
            return pick(" Si ripete ogni anno\(end).", " It repeats every year\(end).", " Se repite cada año\(end).")
        }
    }

    func zoneNote(_ zone: String) -> String {
        pick(" Orario nel fuso \(zone).", " Time is in \(zone).", " Hora de \(zone).")
    }

    var tooComplex: String {
        pick("Questo messaggio contiene più richieste insieme. Senza un'AI a pagamento capisco una cosa per volta, per esempio \"Tennis lunedì alle 6 fino alle 9\". Non ho cambiato niente.",
             "That message holds several requests at once. Without a paid AI I understand one thing at a time, for example \"Tennis Monday 6am to 9am\". Nothing was changed.",
             "Ese mensaje tiene varias peticiones. Sin una IA de pago entiendo una cosa cada vez. No cambié nada.")
    }

    var help: String {
        pick("""
        Non ho capito. Senza un'AI a pagamento capisco frasi semplici, per esempio:
        • "Palestra domani alle 18 per un'ora"
        • "Ricordami di chiamare mamma venerdì alle 10"
        • "Consegna tesina entro il 20 dicembre"
        • "Sposta la palestra alle 19"
        • "Cancella dentista di giovedì"
        • "Ho fatto la tesina"
        • "Cosa ho domani?" oppure "annulla"
        """, """
        I didn't understand. Without a paid AI I understand simple sentences, for example:
        • "Gym tomorrow at 6pm for an hour"
        • "Remind me to call mom Friday at 10"
        • "Essay deadline by December 20"
        • "Move gym to 7pm"
        • "Delete dentist on Thursday"
        • "Done essay"
        • "What do I have tomorrow?" or "undo"
        """, """
        No lo entendí. Sin una IA de pago entiendo frases simples, por ejemplo:
        • "Gimnasio mañana a las 18 por una hora"
        • "Recuérdame llamar a mamá el viernes a las 10"
        • "Mueve el gimnasio a las 19"
        • "¿Qué tengo mañana?"
        """)
    }

    func defaultTitle(_ kind: ActivityKind) -> String {
        switch kind {
        case .reminder: return pick("Promemoria", "Reminder", "Recordatorio")
        case .alarm: return pick("Sveglia", "Alarm", "Alarma")
        case .task: return pick("Attività", "Task", "Tarea")
        case .deadline: return pick("Scadenza", "Deadline", "Fecha límite")
        default: return pick("Evento", "Event", "Evento")
        }
    }

    func askWhen(_ title: String) -> String { pick("Quando vuoi mettere \"\(title)\"? Dimmi giorno e ora.", "When should I put \"\(title)\"? Tell me the day and time.", "¿Cuándo pongo \"\(title)\"?") }
    func askTime(_ title: String) -> String { pick("A che ora \"\(title)\"?", "What time for \"\(title)\"?", "¿A qué hora \"\(title)\"?") }
    func askNewTime(_ title: String) -> String { pick("A quando sposto \"\(title)\"?", "When should I move \"\(title)\" to?", "¿A cuándo muevo \"\(title)\"?") }
    func created(_ what: String) -> String { pick("Fatto: ho aggiunto \(what).", "Done: I added \(what).", "Hecho: añadí \(what).") }
    func moved(_ title: String, _ when: String) -> String { pick("Fatto: ho spostato \"\(title)\" a \(when).", "Done: I moved \"\(title)\" to \(when).", "Hecho: moví \"\(title)\" a \(when).") }
    func deleted(_ title: String) -> String { pick("Fatto: ho eliminato \"\(title)\". Puoi annullare qui sotto.", "Done: I deleted \"\(title)\". You can undo below.", "Hecho: borré \"\(title)\".") }
    func deletedOne(_ title: String, _ when: String) -> String { pick("Fatto: ho tolto \"\(title)\" di \(when). Le altre volte restano.", "Done: I removed \"\(title)\" on \(when). The other times stay.", "Hecho: quité \"\(title)\" del \(when).") }
    func completed(_ title: String) -> String { pick("Fatto: \"\(title)\" segnato come completato.", "Done: \"\(title)\" marked as completed.", "Hecho: \"\(title)\" completado.") }
    func undone(_ title: String) -> String { pick("Annullato: \"\(title)\" è tornato com'era.", "Undone: \"\(title)\" is back as it was.", "Deshecho: \"\(title)\" volvió a como estaba.") }
    func notFound(_ target: String) -> String {
        target.isEmpty ? pick("Non trovo quell'elemento.", "I can't find that item.", "No encuentro ese elemento.")
            : pick("Non trovo \"\(target)\" nei prossimi giorni. Non ho cambiato niente.", "I can't find \"\(target)\" in the coming days. Nothing was changed.", "No encuentro \"\(target)\". No cambié nada.")
    }
    var restWaits: String { pick("Il resto del messaggio lo faccio dopo che mi hai risposto: rimandamelo.", "I'll do the rest of your message after you answer: send it again.", "Haré el resto cuando respondas: envíamelo otra vez.") }
    func overlap(_ names: String) -> String { pick("Si sovrappone a: \(names). Non ho salvato niente. Vuoi salvarlo comunque? Rispondi \"sì\" o \"no\".", "That overlaps: \(names). Nothing is saved yet. Save anyway? Answer \"yes\" or \"no\".", "Se solapa con: \(names). ¿Guardar igualmente? Responde \"sí\" o \"no\".") }
    func noChange(_ reason: String) -> String { pick("Non serviva cambiare niente (\(reason)).", "Nothing needed changing (\(reason)).", "No hacía falta cambiar nada (\(reason)).") }
    func invalid(_ issue: String) -> String { pick("Non ho salvato: dati non validi (\(issue)).", "Not saved: the details aren't valid (\(issue)).", "No guardado: datos no válidos (\(issue)).") }
    func stale(_ title: String) -> String { pick("Non posso annullare: \"\(title)\" è stato modificato dopo. Non ho cambiato niente.", "Can't undo: \"\(title)\" was changed afterwards. Nothing was changed.", "No puedo deshacer: \"\(title)\" cambió después.") }
    func failed(_ message: String) -> String { pick("Salvataggio non riuscito, non è stato salvato niente. \(message)", "Saving failed and nothing was saved. \(message)", "Falló el guardado; no se guardó nada. \(message)") }
    func dayHeader(_ day: String) -> String { pick("Ecco \(day):", "Here's \(day):", "Esto es \(day):") }

    private var locale: Locale { Locale(identifier: language == "it" ? "it_IT" : language == "es" ? "es_ES" : "en_US") }

    func dayName(_ date: Date, zone: TimeZone) -> String {
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.timeZone = zone
        formatter.setLocalizedDateFormatFromTemplate("EEEEdMMMM")
        return formatter.string(from: date)
    }

    func weekdayShort(_ date: Date, zone: TimeZone) -> String {
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.timeZone = zone
        formatter.setLocalizedDateFormatFromTemplate("EEEd")
        return formatter.string(from: date)
    }

    func clock(_ date: Date, zone: TimeZone) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        return String(format: "%02d:%02d", calendar.component(.hour, from: date), calendar.component(.minute, from: date))
    }
}
