import Foundation

/// A chat request understood without a paid AI: by Apple's on-device model or by `RuleBasedParser`.
public struct LocalCommand: Hashable, Sendable {
    public enum Action: String, Sendable, CaseIterable {
        case create, move, delete, complete, list, undo, confirm, decline, unknown, tooComplex
    }

    public struct TimeOfDay: Hashable, Sendable {
        public var hour: Int
        public var minute: Int
        public init(hour: Int, minute: Int) { self.hour = hour; self.minute = minute }
    }

    public var action: Action = .unknown
    public var kind: ActivityKind?
    public var title: String = ""
    /// Words identifying an existing item, for move, delete and complete.
    public var target: String = ""
    public var date: LocalDate?
    public var time: TimeOfDay?
    public var endTime: TimeOfDay?
    public var durationMinutes: Int?
    /// For move: the new day and time. When only one date and time are given they go here.
    public var newDate: LocalDate?
    public var newTime: TimeOfDay?
    public var reminderMinutesBefore: Int?
    public var categoryName: String?
    public var wholeSeries = false
    public var listDays = 1
    /// Weekly repetition on these weekdays (1 = Sunday … 7 = Saturday). Empty means no repetition.
    public var weekdays: Set<Int> = []
    public var repeatFrom: LocalDate?
    public var repeatUntil: LocalDate?
    /// How the repetition advances: every week (on `weekdays`), every day, or every month.
    public enum Rhythm: String, Hashable, Sendable { case weekly, daily, monthly }
    public var rhythm: Rhythm = .weekly
    /// Every `repeatInterval` weeks, days or months ("ogni due settimane").
    public var repeatInterval = 1
    /// Monthly on the n-th weekday ("il primo giovedì del mese": 1; "l'ultimo venerdì": -1).
    public var monthOrdinal: Int?
    /// Monthly on this day number ("il 5 di ogni mese").
    public var monthDay: Int?
    /// True when the message asks for a repeating series.
    public var repeats: Bool { !weekdays.isEmpty || rhythm == .monthly }
    /// Time zone named in the message, such as America/Chicago for "fuso di New Orleans".
    public var timeZoneID: String?
    /// Every explicit calendar date in the message, sorted.
    public var allDates: [LocalDate] = []
    /// "it", "en" or "es".
    public var language = "en"

    public init(action: Action = .unknown, language: String = "en") {
        self.action = action
        self.language = language
    }

    var hasWhen: Bool { date != nil || time != nil || newDate != nil || newTime != nil }
}

/// Understands simple requests in Italian, English and Spanish with no AI at all:
/// actions (add, move, delete, done, what do I have, undo), dates, times, durations and categories.
public enum RuleBasedParser {
    public static func parse(_ text: String, now: Date, timeZone: TimeZone, categories: [ActivityCategory] = [],
                             fallbackLanguage: String = "en") -> LocalCommand {
        var tokens = tokenize(text)
        var command = LocalCommand(language: detectLanguage(tokens.map(\.folded), fallback: fallbackLanguage))
        let joined = " " + tokens.map(\.folded).joined(separator: " ") + " "
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let today = LocalDate(now, in: timeZone)

        // Whole-message intents.
        let trimmed = joined.trimmingCharacters(in: .whitespaces)
        if affirmatives.contains(trimmed) { command.action = .confirm; return command }
        if negatives.contains(trimmed) { command.action = .decline; return command }
        if undoExact.contains(trimmed) || undoPhrases.contains(where: { trimmed.hasPrefix($0) }) {
            command.action = .undo; return command
        }

        // Repeat rhythm: "ogni due settimane", "ogni 3 giorni", "il primo giovedì del mese", "il 5 di ogni mese".
        func markPhrase(_ phrase: String) {
            let parts = phrase.split(separator: " ").map(String.init)
            guard !parts.isEmpty else { return }
            for i in tokens.indices where i + parts.count <= tokens.count && tokens[i..<(i + parts.count)].map(\.folded) == parts {
                markUsed(&tokens, i..<(i + parts.count))
            }
        }
        let countWords: [String: Int] = ["due": 2, "tre": 3, "quattro": 4, "cinque": 5, "sei": 6, "two": 2, "three": 3, "four": 4, "dos": 2, "tres": 3, "cuatro": 4]
        for i in tokens.indices where ["ogni", "every", "cada"].contains(tokens[i].folded) && i + 2 < tokens.count {
            guard let n = Int(tokens[i + 1].folded) ?? countWords[tokens[i + 1].folded], (2...12).contains(n) else { continue }
            let unit = tokens[i + 2].folded
            if ["settimane", "weeks", "semanas"].contains(unit) { command.repeatInterval = n; markUsed(&tokens, i...(i + 2)) }
            else if ["giorni", "days", "dias"].contains(unit) { command.repeatInterval = n; command.rhythm = .daily; markUsed(&tokens, i...(i + 2)) }
            else if ["mesi", "months", "meses"].contains(unit) { command.repeatInterval = n; command.rhythm = .monthly; markUsed(&tokens, i...(i + 2)) }
        }
        let alternateWeeks = ["settimane alterne", "una settimana si e una no", "una settimana si una no", "ogni altra settimana", "every other week",
                              "every two weeks", "biweekly", "fortnightly", "semanas alternas", "ogni quindici giorni", "ogni 15 giorni", "ogni 14 giorni"]
        for phrase in alternateWeeks where joined.contains(" \(phrase) ") {
            command.repeatInterval = 2; markPhrase(phrase)
            for i in tokens.indices where ["a", "ogni"].contains(tokens[i].folded) && i + 1 < tokens.count && tokens[i + 1].used && !tokens[i].used
                && ["settimane", "una"].contains(tokens[i + 1].folded) { tokens[i].used = true }
        }
        if joined.contains(" a giorni alterni ") || joined.contains(" un giorno si e uno no ") || joined.contains(" every other day ") || joined.contains(" dias alternos ") {
            command.repeatInterval = 2; command.rhythm = .daily
            for phrase in ["a giorni alterni", "un giorno si e uno no", "every other day", "dias alternos"] { markPhrase(phrase) }
        }
        let monthPhrases = ["di ogni mese", "del mese", "ogni mese", "una volta al mese", "al mese", "mensile", "mensilmente", "every month", "each month",
                            "of every month", "of each month", "of the month", "monthly", "cada mes", "del mes", "todos los meses", "al mes", "tutti i mesi"]
        let monthly = command.rhythm == .monthly || monthPhrases.contains { joined.contains(" \($0) ") }
        if monthly {
            command.rhythm = .monthly
            for phrase in monthPhrases where joined.contains(" \(phrase) ") { markPhrase(phrase) }
            let ordinals: [String: Int] = ["primo": 1, "prima": 1, "secondo": 2, "seconda": 2, "terzo": 3, "terza": 3, "quarto": 4, "quarta": 4,
                                           "ultimo": -1, "ultima": -1, "first": 1, "second": 2, "third": 3, "fourth": 4, "last": -1,
                                           "primer": 1, "segundo": 2, "tercer": 3, "cuarto": 4]
            for i in tokens.indices where i + 1 < tokens.count && weekdays[tokens[i + 1].folded] != nil {
                guard let ordinal = ordinals[tokens[i].folded] else { continue }
                command.monthOrdinal = ordinal; tokens[i].used = true
                if i > 0, ["il", "l'", "la", "the", "el", "ogni", "every", "on"].contains(tokens[i - 1].folded) { tokens[i - 1].used = true }
            }
            if command.monthOrdinal == nil {
                for i in tokens.indices where !tokens[i].used && i > 0 && ["il", "the", "el", "ogni", "on", "each", "every", "giorno"].contains(tokens[i - 1].folded) {
                    let digits = tokens[i].folded.replacingOccurrences(of: #"(st|nd|rd|th)$"#, with: "", options: .regularExpression)
                    guard let n = Int(digits), (1...31).contains(n), i + 1 >= tokens.count || months[tokens[i + 1].folded] == nil else { continue }
                    command.monthDay = n; tokens[i].used = true; tokens[i - 1].used = true
                    break
                }
            }
        }
        // "ogni secondo sabato", "every other Saturday": every two weeks on that day.
        for i in tokens.indices where !monthly && ["ogni", "every"].contains(tokens[i].folded) && i + 2 < tokens.count
            && ["secondo", "seconda", "other", "altro", "altra"].contains(tokens[i + 1].folded) && weekdays[tokens[i + 2].folded] != nil {
            command.repeatInterval = 2; tokens[i + 1].used = true
        }

        // Dates, times and durations, marking the words they use.
        var dates: [LocalDate] = []
        var times: [(LocalCommand.TimeOfDay, isEnd: Bool)] = []
        var timeAt: [Int] = []
        var explicitDates: [LocalDate] = []
        var weekdaySet: Set<Int> = []
        var weekdayRange = false
        var index = 0
        var weekdayDates: [LocalDate] = []
        var stasera = false
        while index < tokens.count {
            if tokens[index].used { index += 1; continue }
            let word = tokens[index].folded
            let next = index + 1 < tokens.count ? tokens[index + 1].folded : ""
            let prev = index > 0 ? tokens[index - 1].folded : ""

            if let offset = relativeDays[word] {
                dates.append(today.adding(days: offset)); tokens[index].used = true
            } else if word == "tra" || word == "in" || word == "fra" || word == "dentro", let n = number(next),
                      index + 2 < tokens.count, ["giorni", "giorno", "days", "day", "dias", "dia"].contains(tokens[index + 2].folded) {
                dates.append(today.adding(days: n)); markUsed(&tokens, index...(index + 2))
            } else if let weekday = weekdays[word] {
                let prior = index > 0 ? tokens[index - 1].folded : ""
                let forceNext = ["prossimo", "prossima", "next", "proximo", "proxima"].contains(prior) || ["prossimo", "prossima", "next", "proximo"].contains(next)
                let weekdayDate = nextWeekday(weekday, from: now, calendar: calendar, forceNextWeek: forceNext, timeZone: timeZone)
                dates.append(weekdayDate); weekdayDates.append(weekdayDate)
                weekdaySet.insert(weekday)
                tokens[index].used = true
                // "lunedì 28", "giovedì 24": the number is a day of the month when that day is this weekday.
                if let n = Int(next), (1...31).contains(n), index + 2 >= tokens.count || months[tokens[index + 2].folded] == nil,
                   let day = dayOfMonth(n, weekday: weekday, after: today) {
                    dates.append(day); explicitDates.append(day); tokens[index + 1].used = true
                }
                // "da lunedì a venerdì", "dal lunedì al venerdì", "Monday to Friday", "lun-ven".
                var k = index + 1
                if k < tokens.count, ["a", "al", "to", "through", "thru", "-", "hasta", "fino", "till", "until"].contains(tokens[k].folded) {
                    k += 1
                    if k < tokens.count, ["a", "al", "to"].contains(tokens[k].folded) { k += 1 }
                    if k < tokens.count, let last = weekdays[tokens[k].folded] {
                        var day = weekday
                        while day != last { day = day % 7 + 1; weekdaySet.insert(day) }
                        markUsed(&tokens, index...k)
                        weekdayRange = true
                        index = k
                    }
                }
                if forceNext { if ["prossimo", "prossima", "next", "proximo", "proxima"].contains(prior) { tokens[index - 1].used = true } else { tokens[index + 1].used = true } }
                if index > 0, ["il", "di", "on", "el", "this", "questo", "questa", "este", "lo"].contains(tokens[index - 1].folded) { tokens[index - 1].used = true }
            } else if let date = numericDate(word, today: today) {
                dates.append(date); explicitDates.append(date); tokens[index].used = true
            } else if let day = Int(word), day >= 1, day <= 31, ["al", "a", "-", "to", "until"].contains(next), index + 3 < tokens.count,
                      let lastDay = Int(tokens[index + 2].folded), lastDay > day, lastDay <= 31, let month = months[tokens[index + 3].folded] {
                var first = LocalDate(year: today.year, month: month, day: day)
                var last = LocalDate(year: today.year, month: month, day: lastDay)
                if last < today { first.year += 1; last.year += 1 }
                dates += [first, last]; explicitDates += [first, last]; markUsed(&tokens, index...(index + 3))
            } else if ["fine", "end"].contains(word), let month = months[next] ?? (["di", "of"].contains(next) && index + 2 < tokens.count ? months[tokens[index + 2].folded] : nil) {
                // "fino a fine gennaio": the last day of that month.
                var date = LocalDate(year: today.year, month: month, day: daysIn(month: month, year: today.year))
                if date < today { date = LocalDate(year: today.year + 1, month: month, day: daysIn(month: month, year: today.year + 1)) }
                dates.append(date); explicitDates.append(date); markUsed(&tokens, index...(index + (months[next] != nil ? 1 : 2)))
            } else if ["tra", "fra", "in", "entro_"].contains(word), let minutes = durationAt(tokens, index + 1), !tokens.indices.contains(index + 1 + minutes.1) || !["prima", "before"].contains(tokens[index + 1 + minutes.1].folded) {
                // "tra un'ora", "fra 20 minuti", "in 2 hours": a time counted from now.
                let target = now.addingTimeInterval(TimeInterval(minutes.0 * 60))
                dates.append(LocalDate(target, in: timeZone))
                times.append((.init(hour: calendar.component(.hour, from: target), minute: calendar.component(.minute, from: target)), false))
                timeAt.append(index)
                markUsed(&tokens, index...(index + minutes.1))
            } else if let day = number(word), day >= 1, day <= 31, let month = months[next] {
                var year = today.year
                if index + 2 < tokens.count, let y = Int(tokens[index + 2].folded), y > 2000 { year = y; tokens[index + 2].used = true }
                var date = LocalDate(year: year, month: month, day: day)
                if date < today, index + 2 >= tokens.count || Int(tokens[index + 2].folded) == nil { date.year += 1 }
                dates.append(date); explicitDates.append(date); markUsed(&tokens, index...(index + 1))
            } else if let day = number(word), day >= 1, day <= 31, ["di", "of", "de"].contains(next), index + 2 < tokens.count, let month = months[tokens[index + 2].folded] {
                var date = LocalDate(year: today.year, month: month, day: day)
                if index + 3 < tokens.count, let y = Int(tokens[index + 3].folded), y > 2000 {
                    date.year = y; tokens[index + 3].used = true
                } else if date < today { date.year += 1 }
                dates.append(date); explicitDates.append(date); markUsed(&tokens, index...(index + 2))
            } else if let month = months[word], let day = number(next.replacingOccurrences(of: "th", with: "").replacingOccurrences(of: "st", with: "").replacingOccurrences(of: "nd", with: "").replacingOccurrences(of: "rd", with: "")), day >= 1, day <= 31 {
                var date = LocalDate(year: today.year, month: month, day: day)
                if date < today { date.year += 1 }
                dates.append(date); explicitDates.append(date); markUsed(&tokens, index...(index + 1))
            } else if let fixed = namedTimes[word] {
                let isEnd = !times.isEmpty && ["a", "alle", "to", "until", "fino", "hasta"].contains(prev)
                times.append((fixed, isEnd)); timeAt.append(index); tokens[index].used = true
                if isEnd { tokens[index - 1].used = true }
            } else if timeMarkers.contains(word) || endMarkers.contains(word), !looksLikeDate(tokens, at: index + 1),
                      let time = parseTime(next, following: index + 2 < tokens.count ? tokens[index + 2].folded : "") {
                let isEnd = endMarkers.contains(word) && times.last.map { !$0.isEnd } == true
                var value = time.0
                var used = index + 1 + time.1
                if let fraction = minuteWords(tokens, used + 1) { value.minute = fraction.0; used += fraction.1 }
                times.append((value, isEnd)); timeAt.append(index)
                markUsed(&tokens, index...used)
                if index > 0, ["verso", "circa", "around", "about", "sobre"].contains(prev) { tokens[index - 1].used = true }
            } else if let hour = Int(word), (0...23).contains(hour), index > 0, tokens[index - 1].used, relativeDays[prev] != nil || weekdays[prev] != nil,
                      !["ore", "ora", "hours", "minuti", "minutes", "di", "giorni"].contains(next), months[next] == nil {
                times.append((.init(hour: hour, minute: 0), false)); timeAt.append(index); tokens[index].used = true
            } else if let range = timeRange(word) {
                times.append((range.0, false)); times.append((range.1, true)); timeAt += [index, index]; tokens[index].used = true
            } else if word.contains(":") || word.hasSuffix("am") || word.hasSuffix("pm") || word.range(of: #"^\d{1,2}e\d{2}$"#, options: .regularExpression) != nil,
                      let time = parseTime(word, following: next) {
                times.append((time.0, !times.isEmpty && index > 0 && endMarkers.contains(tokens[index - 1].folded))); timeAt.append(index)
                markUsed(&tokens, index...(index + time.1))
            } else if let minutes = durationAt(tokens, index) {
                if index + minutes.1 < tokens.count, ["prima", "before", "antes"].contains(tokens[index + minutes.1].folded) {
                    command.reminderMinutesBefore = minutes.0
                    markUsed(&tokens, index...(index + minutes.1))
                } else {
                    command.durationMinutes = minutes.0
                    markUsed(&tokens, index..<(index + minutes.1))
                }
                if index > 0, ["per", "for", "durata", "por", "di", "da"].contains(tokens[index - 1].folded) { tokens[index - 1].used = true }
            } else if ["tutto", "all", "todo"].contains(word), ["il", "day", "el"].contains(next) {
                command.kind = .allDayEvent
                markUsed(&tokens, index...min(tokens.count - 1, index + (next == "day" ? 1 : 2)))
            } else if word == "stasera" || word == "tonight" || word == "esta" && next == "noche" {
                dates.append(today); tokens[index].used = true
                if word == "esta" { tokens[index + 1].used = true }
                stasera = true
            } else if word == "stamattina" || word == "this" && next == "morning" {
                dates.append(today); tokens[index].used = true
            }
            index += 1
        }

        if stasera, times.isEmpty, let at = tokens.firstIndex(where: { $0.folded == "stasera" || $0.folded == "tonight" }) {
            times.append((.init(hour: 20, minute: 0), false)); timeAt.append(at)
        }
        if stasera { for k in times.indices where times[k].0.hour < 12 && times[k].0.hour >= 1 { times[k].0.hour += 12 } }

        // "di mattina", "di sera", "in the evening" after a time; "domani sera alle 9", "sabato pomeriggio alle 3" before it.
        for i in tokens.indices where !tokens[i].used {
            let word = tokens[i].folded
            let isMorning = ["mattina", "mattino", "morning", "manana_"].contains(word)
            let isLater = ["pomeriggio", "sera", "afternoon", "evening", "tarde", "noche", "night"].contains(word)
            guard isMorning || isLater else { continue }
            var affected: [Int] = []
            if let last = timeAt.lastIndex(where: { $0 < i }), i - timeAt[last] <= 3 {
                affected = timeAt.indices.filter { timeAt[$0] == timeAt[last] }
                // "dalle 9 alle 11 di sera": the start of the same range moves too.
                if let k = affected.first, times[k].isEnd, k > 0, !times[k - 1].isEnd { affected.insert(k - 1, at: 0) }
            } else if let following = timeAt.firstIndex(where: { $0 > i }), timeAt[following] - i <= 2 {
                affected = timeAt.indices.filter { $0 >= following && (timeAt[$0] - i) <= 6 }
            } else { continue }
            tokens[i].used = true
            for j in max(0, i - 2)..<i where ["di", "del", "della", "in", "the", "de", "la"].contains(tokens[j].folded) { tokens[j].used = true }
            if isLater {
                for k in affected where times[k].0.hour < 12 && !(times[k].0.hour == 0 && times[k].isEnd) { times[k].0.hour += 12 }
            }
        }

        if times.isEmpty {
            for i in tokens.indices where !tokens[i].used {
                let word = tokens[i].folded
                let previous = i > 0 ? tokens[i - 1].folded : ""
                guard ["di", "la", "in", "this", "the", "de", "por"].contains(previous) || i == 0 else { continue }
                if ["sera", "evening", "noche"].contains(word) { times.append((.init(hour: 20, minute: 0), false)); timeAt.append(i) }
                else if ["mattina", "morning"].contains(word) { times.append((.init(hour: 9, minute: 0), false)); timeAt.append(i) }
                else if ["pomeriggio", "afternoon", "tarde"].contains(word) { times.append((.init(hour: 15, minute: 0), false)); timeAt.append(i) }
                else { continue }
                tokens[i].used = true
                if i > 0 { tokens[i - 1].used = true }
                break
            }
        }

        for i in tokens.indices where i + 1 < tokens.count && (["stessa", "stesso", "same"].contains(tokens[i].folded) && ["ora", "orario", "time", "hora"].contains(tokens[i + 1].folded)) {
            tokens[i].used = true; tokens[i + 1].used = true
            if i > 0, ["alla", "allo", "at", "the", "a", "la"].contains(tokens[i - 1].folded) { tokens[i - 1].used = true }
        }
        // Day sets: every day, weekdays, weekend.
        var daySetCue = weekdayRange
        let everyDayPhrases = [" ogni giorno ", " tutti i giorni ", " every day ", " everyday ", " daily ", " todos los dias ", " cada dia ",
                               " ogni mattina ", " ogni sera ", " every morning ", " every evening ", " ogni pomeriggio ",
                               " tutte le mattine ", " tutte le sere ", " tutti i pomeriggi ", " tutte le notti ", " ogni notte "]
        let workdayPhrases = [" feriali ", " giorni lavorativi ", " weekdays ", " every weekday ", " dias laborables ", " infrasettimanali "]
        let weekendPhrases = [" weekend ", " fine settimana ", " fin de semana ", " weekends "]
        if workdayPhrases.contains(where: { joined.contains($0) }) {
            weekdaySet.formUnion([2, 3, 4, 5, 6]); daySetCue = true
        } else if weekendPhrases.contains(where: { joined.contains($0) }) {
            weekdaySet.formUnion([1, 7]); daySetCue = true
        } else if weekdaySet.isEmpty, everyDayPhrases.contains(where: { joined.contains($0) }) {
            weekdaySet = [1, 2, 3, 4, 5, 6, 7]; daySetCue = true
        }
        if daySetCue {
            let setWords: Set<String> = ["ogni", "giorno", "giorni", "tutti", "every", "day", "everyday", "daily", "todos", "cada", "dia", "dias",
                                         "feriali", "lavorativi", "weekdays", "weekday", "weekend", "weekends", "fine", "settimana", "infrasettimanali", "fin", "semana"]
            for i in tokens.indices where setWords.contains(tokens[i].folded) { tokens[i].used = true }
            for i in tokens.indices where ["mattina", "sera", "pomeriggio", "notte", "morning", "evening"].contains(tokens[i].folded) && i > 0 && tokens[i - 1].folded == "ogni" {
                tokens[i].used = true
            }
            for i in tokens.indices where ["mattine", "sere", "pomeriggi", "notti"].contains(tokens[i].folded) && i > 1
                && ["le", "i"].contains(tokens[i - 1].folded) && ["tutte", "tutti"].contains(tokens[i - 2].folded) {
                tokens[i].used = true; tokens[i - 1].used = true; tokens[i - 2].used = true
            }
        }

        // Time zone ("con il fuso di New Orleans", "New York time").
        if joined.contains(" ora italiana ") || joined.contains(" orario italiano ") || joined.contains(" italian time ") {
            command.timeZoneID = "Europe/Rome"
            for i in tokens.indices where ["ora", "orario", "italiana", "italiano", "italian", "time"].contains(tokens[i].folded) && (i + 1 < tokens.count && ["italiana", "italiano", "time"].contains(tokens[i + 1].folded) || ["italiana", "italiano", "italian"].contains(tokens[i].folded)) {
                tokens[i].used = true
            }
        } else if zoneCues.contains(where: { joined.contains(" \($0) ") }) {
            for (city, zone) in cityZones where joined.contains(" \(city) ") {
                command.timeZoneID = zone
                let parts = city.split(separator: " ").map(String.init)
                for i in tokens.indices where i + parts.count <= tokens.count && Array(tokens[i..<(i + parts.count)].map(\.folded)) == parts {
                    markUsed(&tokens, i..<(i + parts.count))
                }
                for i in tokens.indices where zoneCues.contains(tokens[i].folded) || ["fuso", "orario", "locale"].contains(tokens[i].folded)
                    || (["ora", "hora"].contains(tokens[i].folded) && i + 1 < tokens.count && ["di", "de", "locale"].contains(tokens[i + 1].folded)) { tokens[i].used = true }
                break
            }
        }

        // Repetition: several weekdays, "ogni lunedì", or a date range.
        let articleWeekday = tokens.indices.contains { i in weekdays[tokens[i].folded] != nil && i > 0 && ["il", "i", "la", "le"].contains(tokens[i - 1].folded) }
        let rangeCue = joined.contains(" dal ") || joined.contains(" fino ") || joined.contains(" until ") || joined.contains(" from ")
        let everyCue = joined.contains(" ogni ") || joined.contains(" every ") || joined.contains(" each ") || joined.contains(" cada ") || joined.contains(" tutti i ") || joined.contains(" tutte le ")
            || joined.contains(" todos los ") || joined.contains(" todas las ") || (articleWeekday && rangeCue && !explicitDates.isEmpty)
        let sortedExplicit = explicitDates.sorted()
        if !weekdaySet.isEmpty, everyCue || daySetCue || weekdaySet.count >= 2 || sortedExplicit.count >= 2 {
            command.weekdays = weekdaySet
            for i in tokens.indices where ["ogni", "every", "each", "cada"].contains(tokens[i].folded) { tokens[i].used = true }
            for i in tokens.indices where ["tutti", "tutte", "todos", "todas"].contains(tokens[i].folded) {
                tokens[i].used = true
                if i + 1 < tokens.count, ["i", "le", "los", "las"].contains(tokens[i + 1].folded) { tokens[i + 1].used = true }
            }
            for i in tokens.indices where ["settimana", "week", "weekly", "settimanale", "semana"].contains(tokens[i].folded) { tokens[i].used = true }
            if let first = sortedExplicit.first, sortedExplicit.count >= 2 {
                command.repeatFrom = first
                command.repeatUntil = sortedExplicit.last
            } else if let only = sortedExplicit.first {
                let fromCue = [" dal ", " da ", " from ", " desde ", " a partire ", " starting "].contains { cue in
                    guard let range = joined.range(of: cue) else { return false }
                    return !joined[range.upperBound...].contains(" fino ") && !joined[range.upperBound...].contains(" until ")
                } && !joined.contains(" fino ") && !joined.contains(" until ") && !joined.contains(" hasta ")
                if fromCue { command.repeatFrom = only } else { command.repeatUntil = only }
            }
            dates = [command.repeatFrom ?? today]
        } else if !explicitDates.isEmpty, !weekdayDates.isEmpty {
            // "lunedì 4 gennaio": the written date wins over the next Monday.
            dates.removeAll { weekdayDates.contains($0) && !explicitDates.contains($0) }
        }
        command.allDates = sortedExplicit

        // A rhythm other than every week ("ogni 3 giorni", "il 5 di ogni mese", "ogni due settimane").
        if command.rhythm != .weekly || command.repeatInterval > 1 {
            func weekday(of day: LocalDate) -> Int { calendar.component(.weekday, from: day.startOfDay(in: timeZone).addingTimeInterval(43_200)) }
            let untilCue = joined.contains(" fino ") || joined.contains(" until ") || joined.contains(" hasta ") || joined.contains(" till ")
            if command.repeatFrom == nil, command.repeatUntil == nil, untilCue, let last = sortedExplicit.last {
                command.repeatUntil = last
                if sortedExplicit.count >= 2 { command.repeatFrom = sortedExplicit.first }
                dates.removeAll { $0 == last }
            }
            switch command.rhythm {
            case .daily:
                command.weekdays = Set(1...7)
            case .weekly:
                if command.weekdays.isEmpty { command.weekdays = weekdaySet.isEmpty ? [weekday(of: dates.first ?? today)] : weekdaySet }
            case .monthly:
                command.weekdays = command.monthOrdinal != nil ? weekdaySet : []
                if command.monthOrdinal != nil, weekdaySet.isEmpty { command.monthOrdinal = nil }
                if let n = command.monthDay {
                    var day = command.repeatFrom ?? today
                    for _ in 0..<62 where day.day != n { day = day.adding(days: 1) }
                    dates = [day]
                } else if command.monthOrdinal != nil {
                    dates = [command.repeatFrom ?? today]
                }
            }
            if command.repeatFrom == nil, command.rhythm == .monthly || command.rhythm == .daily, let first = dates.first { command.repeatFrom = first }
        }

        // Action.
        var verb = tokens.firstIndex { !$0.used && actionWords[$0.folded] != nil }
        let listIntent = listPhrases.contains { joined.contains(" \($0) ") } && !joined.contains(" ricordami ")
        // "Fatto: comprare il latte", "segna come fatto …", "done: …".
        let doneLead = ["fatto", "fatta", "done", "hecho", "completato", "completata"].contains(tokens.first?.folded ?? "")
        let doneAs = joined.contains(" come fatto ") || joined.contains(" come fatta ") || joined.contains(" as done ") || joined.contains(" come completato ")
        if doneLead || doneAs {
            for i in tokens.indices where ["fatto", "fatta", "done", "hecho", "come", "as", "segna", "segnalo", "mark", "completato", "completata"].contains(tokens[i].folded) { tokens[i].used = true }
            verb = nil
            command.action = .complete
        }
        if command.action == .complete {
        } else if listIntent {
            command.action = .list
            if [" quando ", " when is ", " when do i have ", " cuando "].contains(where: { joined.contains($0) }) {
                let skip: Set<String> = ["quando", "ho", "e", "when", "is", "do", "i", "have", "cuando", "tengo", "es", "my", "il", "la", "lo", "l'", "the", "mio", "mia"]
                command.target = tokens.filter { !$0.used && !skip.contains($0.folded) && !stopwords.contains($0.folded) }.map(\.original).joined(separator: " ")
            }
            for i in tokens.indices where !tokens[i].used { tokens[i].used = true }
            if joined.contains(" settimana ") || joined.contains(" week ") || joined.contains(" semana ") { command.listDays = 7 }
        } else if let verb {
            command.action = actionWords[tokens[verb].folded]!
            tokens[verb].used = true
            if command.action == .complete, verb + 2 < tokens.count, tokens[verb + 1].folded == "come" { markUsed(&tokens, (verb + 1)...(verb + 2)) }
        } else if joined.contains(" ho finito ") || joined.contains(" ho fatto ") || joined.hasSuffix(" fatto ") || joined.hasSuffix(" done ") || joined.hasSuffix(" fatta ") {
            command.action = .complete
            for i in tokens.indices where ["ho", "finito", "fatto", "fatta", "done"].contains(tokens[i].folded) { tokens[i].used = true }
        } else if dates.isEmpty, times.isEmpty, let participle = tokens.firstIndex(where: { !$0.used && isParticiple($0.folded) }),
                  tokens.filter({ !$0.used && !stopwords.contains($0.folded) && !fillers.contains($0.folded) }).count >= 2 {
            // "Ho comprato il latte", "latte comprato": something on the list is done.
            command.action = .complete
            tokens[participle].used = true
            for i in tokens.indices where ["ho", "abbiamo", "i", "have"].contains(tokens[i].folded) { tokens[i].used = true }
        } else if !dates.isEmpty || !times.isEmpty || command.durationMinutes != nil {
            command.action = .create
        }
        if command.action != .delete, cancelledPhrases.contains(where: { joined.contains($0) }) {
            command.action = .delete
            for i in tokens.indices where ["e", "è", "stato", "stata", "annullato", "annullata", "saltato", "saltata", "cancellato", "cancellata", "is", "cancelled", "canceled", "salta"].contains(tokens[i].folded) { tokens[i].used = true }
        }
        if movePhrases.contains(where: { joined.contains($0) }) {
            command.action = .move
            for i in tokens.indices where ["deve", "andare", "va", "spostata", "spostato", "essere", "ovvero", "cioe", "invece", "che", "e", "stato", "stata", "aggiornalo", "aggiornala", "ho", "metti", "mettilo", "mettila", "ha", "hanno", "anticipato", "rimandato", "posticipato"].contains(tokens[i].folded) { tokens[i].used = true }
            // "Il dentista ha spostato l'appuntamento": "appuntamento" only names the item when nothing else does.
            let named = tokens.filter { !$0.used && !stopwords.contains($0.folded) && !["appuntamento", "l'", "lo", "il"].contains($0.folded) }
            if !named.isEmpty { for i in tokens.indices where ["appuntamento", "l'"].contains(tokens[i].folded) { tokens[i].used = true } }
        }
        if command.action == .delete, joined.contains(" annulla ") && tokens.filter({ !$0.used && !stopwords.contains($0.folded) }).isEmpty {
            command.action = .undo
        }
        // "Cancel" in Italian (annulla) on its own means undo; "annulla la palestra" means delete.

        if let i = tokens.firstIndex(where: { $0.folded == "giorno" }), i + 1 < tokens.count, ["prima"].contains(tokens[i + 1].folded) {
            command.reminderMinutesBefore = 1440
            markUsed(&tokens, max(0, i - 1)...(i + 1))
        }
        // Kind.
        for i in tokens.indices where !tokens[i].used {
            if tokens[i].folded == "due", command.language != "en" { continue }
            if let kind = kindWords[tokens[i].folded] {
                // "… e ricordamelo": an alert on the item, not a separate reminder.
                let alertOnly = ["ricordamelo", "ricordatelo", "avvisami"].contains(tokens[i].folded) && tokens[..<i].contains { !$0.used && !stopwords.contains($0.folded) }
                if alertOnly { tokens[i].used = true; continue }
                if command.kind == nil { command.kind = kind }
                tokens[i].used = kindConsumed.contains(tokens[i].folded)
                if command.action == .unknown, kind == .reminder || kind == .alarm { command.action = .create }
            }
        }
        if command.action == .unknown, tokens.contains(where: { ["devo", "need", "tengo", "must"].contains($0.folded) }) {
            command.action = .create
            if command.kind == nil { command.kind = .task }
        }
        if command.kind == .task, joined.contains(" entro "), !dates.isEmpty { command.kind = .deadline }
        if command.kind == .deadline, joined.contains(" entro ") || joined.contains(" by ") || joined.contains(" antes ") {
            for i in tokens.indices where ["entro", "by"].contains(tokens[i].folded) { tokens[i].used = true }
        }
        if [.move, .delete, .complete].contains(command.action), joined.contains(" tutte ") || joined.contains(" serie ") || joined.contains(" series ") || joined.contains(" sempre ") || joined.contains(" every ") || joined.contains(" all of ") {
            command.wholeSeries = true
            for i in tokens.indices where ["tutte", "serie", "series", "sempre"].contains(tokens[i].folded) { tokens[i].used = true }
        }

        // Category from keywords or names; "categoria Lavoro" wins.
        if let i = tokens.firstIndex(where: { ["categoria", "category", "categoría"].contains($0.folded) }), i + 1 < tokens.count,
           let match = categories.first(where: { fold($0.name) == tokens[i + 1].folded }) {
            command.categoryName = match.name
            tokens[i].used = true; tokens[i + 1].used = true
            if i > 0, ["in", "nella", "with", "en"].contains(tokens[i - 1].folded) { tokens[i - 1].used = true }
        }
        for token in tokens where command.categoryName == nil {
            if let name = categoryKeywords[token.folded], categories.contains(where: { $0.name == name }) { command.categoryName = name; break }
            if let match = categories.first(where: { fold($0.name) == token.folded }) { command.categoryName = match.name; break }
        }

        // Title or target from what is left.
        // Connector words touching a date, time or zone belong to it ("dal 18 gennaio", "lunedì e mercoledì").
        var changed = true
        while changed {
            changed = false
            for i in tokens.indices where !tokens[i].used && connectors.contains(tokens[i].folded) {
                let left = i > 0 && tokens[i - 1].used
                let right = i + 1 < tokens.count && tokens[i + 1].used
                if left || right { tokens[i].used = true; changed = true }
            }
        }
        // "Cena con Lollo stasera ricordamelo per tempo": the title ends before "ricordamelo".
        var cutIndex = tokens.count
        if let cut = tokens.firstIndex(where: { ["ricordamelo", "ricordatelo", "avvisami", "ricordarmelo"].contains($0.folded) }),
           tokens[..<cut].contains(where: { !$0.used && !stopwords.contains($0.folded) }) {
            cutIndex = cut
        }
        let words = tokens[..<cutIndex].filter { !$0.used }.map(\.original)
        let cleaned = trimStopwords(words)
        switch command.action {
        case .move, .delete, .complete:
            var targetWords = cleaned
            if let cut = targetWords.firstIndex(where: { cutWords.contains(fold($0)) }), cut > 0 { targetWords = Array(targetWords[..<cut]) }
            while let first = targetWords.first, fillers.contains(fold(first)) || stopwords.contains(fold(first)) || chatter.contains(fold(first)) { targetWords.removeFirst() }
            command.target = joinTitle(targetWords)
            if dates.count >= 2 { command.date = dates[0]; command.newDate = dates[1] } else { command.newDate = dates.first }
            let starts = times.filter { !$0.isEnd }.map(\.0)
            if command.action == .move {
                command.newTime = starts.last
                if starts.count >= 2 { command.time = starts[0] }
                command.endTime = times.last { $0.isEnd }?.0
                if command.action == .move, command.newDate == nil, command.newTime == nil, let first = dates.first { command.newDate = first }
            } else {
                command.date = command.date ?? command.newDate
                command.time = starts.first
                command.newDate = nil
            }
        default:
            var title = cleaned
            if title.first.map({ ["di", "to", "de", "che", "that"].contains(fold($0)) }) == true { title.removeFirst() }
            // Chatter before the real content: "Ciao ABBO! Volevo dirti che …", "Mi segni …".
            let folded = title.map(fold)
            if let che = folded.firstIndex(of: "che"), che <= 5, folded[..<che].contains(where: { ["dirti", "dire", "dico", "informarti", "ricordarti", "sapere"].contains($0) }) {
                title = Array(title[(che + 1)...])
            }
            command.date = dates.first
            if command.weekdays.isEmpty, sortedExplicit.count == 2, times.isEmpty { command.repeatUntil = nil }
            command.time = times.first { !$0.isEnd }?.0
            command.endTime = times.first { $0.isEnd }?.0
            if command.action == .list, command.date == nil { command.date = today }
            // Drop leading chatter ("ho anche tennis" → "Tennis") and anything after "ricordamelo".
            if let cut = title.firstIndex(where: { cutWords.contains(fold($0)) }), cut > 0 { title = Array(title[..<cut]) }
            let infinitiveLead = title.first.map { first in
                let f = fold(first)
                return ["fare", "andare"].contains(f) && title.count > 1
            } ?? false
            while let first = title.first, fillers.contains(fold(first)) || stopwords.contains(fold(first)) || chatter.contains(fold(first)) { title.removeFirst() }
            title = trimStopwords(title)
            command.title = capitalized(joinTitle(title))
            if command.kind == nil, command.time == nil, title.map(fold).contains(where: { allDayWords.contains($0) }) { command.kind = .allDayEvent }
            if command.kind == nil, infinitiveLead, command.time == nil, command.weekdays.isEmpty { command.kind = .task }
            // "aggiungi di scrivere…", "ricordami di chiamare…": an action to do is a reminder when it has a time, else a task.
            if command.kind == nil, let first = title.first.map(fold), command.language == "it",
               first.count > 4, ["are", "ere", "ire"].contains(String(first.suffix(3))), command.weekdays.isEmpty, command.endTime == nil {
                command.kind = command.time != nil ? .reminder : .task
            }
            // Free mode only handles one short request. A long description is not turned into a junk item.
            if command.action == .create, title.count > 8 || dates.count > 1 && times.count > 2 {
                command.action = .tooComplex
            }
        }
        return command
    }

    // MARK: Tokens

    struct Token { var original: String; var folded: String; var used = false }

    static func fold(_ text: String) -> String {
        text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX")).lowercased()
    }

    static func tokenize(_ text: String) -> [Token] {
        let normalized = text.replacingOccurrences(of: "’", with: "'")
        var result: [Token] = []
        for raw in normalized.split(whereSeparator: { $0.isWhitespace }) {
            var piece = String(raw).trimmingCharacters(in: CharacterSet(charactersIn: ",.!?;\"()"))
            while piece.hasSuffix(":") { piece.removeLast() }
            if piece.isEmpty { continue }
            // Split Italian elisions like "all'una", "dell'esame", "l'appuntamento".
            if let apostrophe = piece.firstIndex(of: "'"), piece.distance(from: piece.startIndex, to: apostrophe) <= 4,
               !["un'ora", "mezz'ora", "un'oretta"].contains(fold(piece)) {
                let head = String(piece[...apostrophe])
                let tail = String(piece[piece.index(after: apostrophe)...])
                result.append(Token(original: head, folded: fold(head)))
                piece = tail
                if piece.isEmpty { continue }
            }
            let dashParts = piece.split(separator: "-").map(String.init)
            func fullDay(_ text: String) -> String? {
                let f = fold(text)
                return weekdays[f] != nil ? f : dayAbbreviations[f]
            }
            if dashParts.count == 2, let first = fullDay(dashParts[0]), let second = fullDay(dashParts[1]) {
                result.append(Token(original: dashParts[0], folded: first))
                result.append(Token(original: "-", folded: "-"))
                result.append(Token(original: dashParts[1], folded: second))
                continue
            }
            result.append(Token(original: piece, folded: corrected(fold(piece))))
        }
        // Short day names before a time: "dentista ven 10", "cena giov 20:30".
        let shortDays: [String: String] = ["lun": "lunedi", "mar": "martedi", "mart": "martedi", "mer": "mercoledi", "merc": "mercoledi",
                                           "gio": "giovedi", "giov": "giovedi", "ven": "venerdi", "sab": "sabato", "dom": "domenica"]
        for i in result.indices where i + 1 < result.count {
            guard let full = shortDays[result[i].folded] else { continue }
            let next = result[i + 1].folded
            if next.first?.isNumber == true || ["ore", "alle", "h", "dalle", "mattina", "sera", "pomeriggio", "prossimo"].contains(next) {
                result[i].folded = full
            }
        }
        return result
    }

    /// Fixes small typos in the words ABBO relies on ("domaniu" → "domani", "ricodami" → "ricordami").
    static func corrected(_ word: String) -> String {
        guard word.count >= 5, Int(word) == nil, !fuzzyVocabulary.contains(word), !["mattine", "pomeriggi", "settimane"].contains(word), stopwords.contains(word) == false else { return word }
        if word.count == 5 {
            let close = Set(weekdays.keys).union(relativeDays.keys).filter { $0.count >= 6 && ScheduleImport.editDistance($0, word) == 1 }
            return close.count == 1 ? close.first! : word
        }
        let limit = word.count >= 9 ? 2 : 1
        let matches = fuzzyVocabulary.filter { abs($0.count - word.count) <= limit && ScheduleImport.editDistance($0, word) <= limit }
        return matches.count == 1 ? matches.first! : word
    }

    static let fuzzyVocabulary: Set<String> = {
        var words = Set(relativeDays.keys).union(weekdays.keys).union(kindWords.keys)
        words.formUnion(months.keys.filter { $0.count >= 5 })
        words.formUnion(["mattina", "pomeriggio", "settimana", "ricordamelo", "tomorrow", "morning", "evening"])
        return words.filter { $0.count >= 5 }
    }()

    /// "8 maggio", "8 di maggio": a number followed by a month is a date, not a time.
    static func looksLikeDate(_ tokens: [Token], at index: Int) -> Bool {
        guard index + 1 < tokens.count, number(tokens[index].folded) != nil else { return false }
        if months[tokens[index + 1].folded] != nil { return true }
        return index + 2 < tokens.count && ["di", "of", "de"].contains(tokens[index + 1].folded) && months[tokens[index + 2].folded] != nil
    }

    static func markUsed(_ tokens: inout [Token], _ range: ClosedRange<Int>) {
        for i in range where i < tokens.count { tokens[i].used = true }
    }

    static func markUsed(_ tokens: inout [Token], _ range: Range<Int>) {
        for i in range where i < tokens.count { tokens[i].used = true }
    }

    static func trimStopwords(_ words: [String]) -> [String] {
        var list = words
        while let first = list.first, stopwords.contains(fold(first)) { list.removeFirst() }
        while let last = list.last, stopwords.contains(fold(last)) { list.removeLast() }
        return list
    }

    /// Joins title words, keeping elisions together: "dell'" + "Inter" → "dell'Inter".
    static func joinTitle(_ words: [String]) -> String {
        var out = ""
        for word in words {
            if out.isEmpty || out.hasSuffix("'") { out += word } else { out += " " + word }
        }
        return out
    }

    /// Italian past participles that mean "done": comprato, finito, pagato, consegnata.
    static func isParticiple(_ word: String) -> Bool {
        guard word.count >= 6, !["stato", "stata", "fatto_"].contains(word) else { return false }
        return ["ato", "ata", "uto", "uta", "ito", "ita", "ati", "ate"].contains(String(word.suffix(3))) && !participleExceptions.contains(word)
    }
    static let participleExceptions: Set<String> = ["appuntamento", "mercato", "sabato", "risultato", "avvocato", "senato", "piatto", "gelato", "dentito", "partita", "uscita", "gita", "visita", "salita", "vita", "dito", "invito", "invitato", "pomodoro", "tempo", "durata", "entrata", "serata", "giornata", "mattinata", "nuotata", "corsa", "spesa", "ufficio", "condominio", "stato_", "vestito", "biscotto", "minuto", "minuti", "saluto", "contenuto", "istituto", "liceo", "ruota", "mercato_"]

    static func capitalized(_ text: String) -> String {
        guard let first = text.first else { return text }
        return first.uppercased() + text.dropFirst()
    }

    static func detectLanguage(_ words: [String], fallback: String) -> String {
        let italian: Set<String> = ["domani", "oggi", "alle", "sposta", "cancella", "ricordami", "aggiungi", "il", "la", "di", "per", "con", "cosa", "ho", "lunedi", "martedi", "mercoledi", "giovedi", "venerdi", "sabato", "domenica", "palestra", "fatto", "dopodomani", "annulla", "metti", "ora", "ore", "sveglia", "devo", "si", "elimina", "tra", "settimana"]
        let spanish: Set<String> = ["manana", "hoy", "las", "mueve", "borra", "recuerdame", "agrega", "el", "que", "tengo", "lunes", "martes", "miercoles", "jueves", "viernes", "domingo", "gimnasio", "semana", "pasado"]
        let english: Set<String> = ["tomorrow", "today", "at", "move", "delete", "remind", "me", "add", "the", "what", "do", "have", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday", "gym", "done", "undo", "next", "for", "hour", "week", "yes"]
        let scores = [("it", words.filter { italian.contains($0) }.count), ("es", words.filter { spanish.contains($0) }.count), ("en", words.filter { english.contains($0) }.count)]
        let best = scores.max { $0.1 < $1.1 }!
        return best.1 == 0 ? fallback : best.0
    }

    // MARK: Numbers, dates and times

    static func number(_ word: String) -> Int? {
        if let n = Int(word) { return n }
        return numberWords[word]
    }

    static func numericDate(_ word: String, today: LocalDate) -> LocalDate? {
        let iso = word.split(separator: "-").compactMap { Int($0) }
        if iso.count == 3, iso[0] > 1900 { return valid(iso[0], iso[1], iso[2]) }
        let parts = word.split(whereSeparator: { $0 == "/" || $0 == "-" }).compactMap { Int($0) }
        guard parts.count >= 2, parts.count <= 3, word.contains("/") || (word.contains("-") && parts.count == 3) else { return nil }
        var year = parts.count == 3 ? parts[2] : today.year
        if year < 100 { year += 2000 }
        guard var date = valid(year, parts[1], parts[0]) else { return nil }
        if parts.count == 2, date < today { date.year += 1 }
        return date
    }

    static func valid(_ year: Int, _ month: Int, _ day: Int) -> LocalDate? {
        guard (1...12).contains(month), (1...31).contains(day) else { return nil }
        return LocalDate(year: year, month: month, day: day)
    }

    /// Parses "15", "15:30", "15.30", "3pm", "3:30pm", "h15"; `following` may be "am"/"pm" or "di sera".
    /// Returns the time and how many extra tokens it used.
    static func parseTime(_ word: String, following: String) -> (LocalCommand.TimeOfDay, Int)? {
        if let named = namedTimes[word] { return (named, 0) }
        var text = word.hasPrefix("h") ? String(word.dropFirst()) : word
        var extra = 0
        var meridiem = ""
        for suffix in ["am", "pm"] where text.hasSuffix(suffix) {
            meridiem = suffix; text = String(text.dropLast(2))
        }
        if meridiem.isEmpty, ["am", "pm", "a.m", "p.m"].contains(following) { meridiem = String(following.prefix(1)) + "m"; extra = 1 }
        if text.contains("e"), text.split(separator: "e").count == 2, text.split(separator: "e").allSatisfy({ Int($0) != nil }) {
            text = text.replacingOccurrences(of: "e", with: ":")
        }
        let parts = text.split(whereSeparator: { $0 == ":" || $0 == "." }).map(String.init)
        guard let first = parts.first, var hour = number(first), parts.count <= 2 else { return nil }
        let minute = parts.count == 2 ? Int(parts[1]) ?? -1 : 0
        guard (0...23).contains(hour), (0...59).contains(minute) else { return nil }
        if meridiem == "pm", hour < 12 { hour += 12 }
        if meridiem == "am", hour == 12 { hour = 0 }
        if meridiem.isEmpty, ["sera", "pomeriggio", "evening", "tarde", "noche"].contains(following), hour < 12 { hour += 12; extra = 1 }
        return (.init(hour: hour, minute: minute), extra)
    }

    /// "e mezza", "e mezzo", "e un quarto", "e tre quarti", "e trenta" after an hour. Returns minutes and tokens used.
    static func minuteWords(_ tokens: [Token], _ index: Int) -> (Int, Int)? {
        guard index + 1 < tokens.count, ["e", "and", "y"].contains(tokens[index].folded) else { return nil }
        let a = tokens[index + 1].folded
        let b = index + 2 < tokens.count ? tokens[index + 2].folded : ""
        if ["mezza", "mezzo", "media", "half"].contains(a) { return (30, 2) }
        if ["un", "a", "cuarto_"].contains(a), ["quarto", "quarter", "cuarto"].contains(b) { return (15, 3) }
        if a == "cuarto" { return (15, 2) }
        if a == "tre", b == "quarti" { return (45, 3) }
        if let n = number(a), [5, 10, 15, 20, 25, 30, 40, 45, 50].contains(n), !["ore", "ora", "minuti", "hours"].contains(b) { return (n, 2) }
        return nil
    }

    /// The date with day-of-month `n` that falls on `weekday`, this month or the next, not before `today`.
    static func dayOfMonth(_ n: Int, weekday: Int, after today: LocalDate) -> LocalDate? {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        for shift in 0...2 {
            var month = today.month + shift, year = today.year
            if month > 12 { month -= 12; year += 1 }
            guard n <= daysIn(month: month, year: year) else { continue }
            let candidate = LocalDate(year: year, month: month, day: n)
            guard !(candidate < today) else { continue }
            if calendar.component(.weekday, from: candidate.startOfDay(in: calendar.timeZone)) == weekday { return candidate }
        }
        return nil
    }

    static func daysIn(month: Int, year: Int) -> Int {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let date = LocalDate(year: year, month: month, day: 1).startOfDay(in: calendar.timeZone)
        return calendar.range(of: .day, in: .month, for: date)?.count ?? 30
    }

    static func timeRange(_ word: String) -> (LocalCommand.TimeOfDay, LocalCommand.TimeOfDay)? {
        let parts = word.split(separator: "-").map(String.init)
        guard parts.count == 2, var start = parseTime(parts[0], following: ""), let end = parseTime(parts[1], following: ""),
              parts[0].count <= 7, parts[1].count <= 7 else { return nil }
        if parts[1].hasSuffix("pm"), !parts[0].hasSuffix("am"), !parts[0].hasSuffix("pm"), start.0.hour < 12, start.0.hour + 12 <= end.0.hour {
            start.0.hour += 12
        }
        return (start.0, end.0)
    }

    /// "un'ora", "2 ore", "30 minuti", "1 hour", "half an hour", "90 min", "1h30". Returns minutes and tokens used.
    static func durationAt(_ tokens: [Token], _ index: Int) -> (Int, Int)? {
        let word = tokens[index].folded
        let next = index + 1 < tokens.count ? tokens[index + 1].folded : ""
        let third = index + 2 < tokens.count ? tokens[index + 2].folded : ""
        switch word {
        case "un'ora", "un'oretta":
            if next == "e", ["mezza", "mezzo"].contains(third) { return (90, 3) }
            return (60, 1)
        case "mezz'ora": return (30, 1)
        case "mezzora": return (30, 1)
        default: break
        }
        if word == "an" || word == "one" || word == "un" || word == "una", ["hour", "ora", "hora"].contains(next) { return (60, 2) }
        if word == "half", next == "an", third == "hour" { return (30, 3) }
        if word == "media", next == "hora" { return (30, 2) }
        if word.hasSuffix("h"), let h = Int(word.dropLast()) { return (h * 60, 1) }
        if word.hasSuffix("min"), let m = Int(word.dropLast(3)) { return (m, 1) }
        if word.contains("h"), !word.contains(":"), let h = Int(word.split(separator: "h").first ?? ""), let m = Int(word.split(separator: "h").last ?? ""), word.split(separator: "h").count == 2 {
            return (h * 60 + m, 1)
        }
        guard let n = number(word) else { return nil }
        if ["ore", "ora", "hours", "hour", "hrs", "hr", "h", "horas", "hora"].contains(next) {
            var minutes = n * 60
            var used = 2
            if third == "e" || third == "and" || third == "y", index + 3 < tokens.count, tokens[index + 3].folded == "mezza" || tokens[index + 3].folded == "half" || tokens[index + 3].folded == "media" {
                minutes += 30; used = 4
            }
            return (minutes, used)
        }
        if ["minuti", "minuto", "minutes", "minute", "min", "minutos", "mins"].contains(next) { return (n, 2) }
        return nil
    }

    static func nextWeekday(_ weekday: Int, from now: Date, calendar: Calendar, forceNextWeek: Bool, timeZone: TimeZone) -> LocalDate {
        let current = calendar.component(.weekday, from: now)
        var delta = (weekday - current + 7) % 7
        if forceNextWeek && delta == 0 { delta = 7 }
        return LocalDate(now, in: timeZone).adding(days: delta)
    }

    // MARK: Vocabulary

    static let dayAbbreviations: [String: String] = [
        "lun": "lunedi", "mar": "martedi", "mer": "mercoledi", "gio": "giovedi", "ven": "venerdi", "sab": "sabato", "dom": "domenica",
        "mon": "monday", "tue": "tuesday", "wed": "wednesday", "thu": "thursday", "fri": "friday", "sat": "saturday", "sun": "sunday",
    ]
    static let movePhrases = [" stato spostat", " stata spostat", " aggiornalo ", " aggiornala ", " deve andare ", " deve essere spostat", " va spostat", " spostala ", " spostalo ", " spostali ", " spostale ",
                              " anticipala ", " posticipala ", " rimandala ", " rimandalo ", " ha spostato ", " hanno spostato ", " ha anticipato ", " ha rimandato ", " ha posticipato ", " needs to move ", " should be at ", " move it "]
    static let cutWords: Set<String> = ["ricordamelo", "ricordatelo", "remind", "avvisami", "please", "perfavore", "segnamelo", "segnalo", "mettila", "mettilo",
                                        "mettimela", "mettimelo", "aggiornalo", "aggiornala", "grazie", "segni", "segnami", "segneresti", "thanks", "gracias"]
    static let chatter: Set<String> = ["ciao", "abbo", "volevo", "dirti", "allora", "dovrei", "vorrei", "potresti", "puoi", "segni", "segnami", "segna", "mettimi",
                                       "calendario", "agenda", "nel", "in", "non", "vado", "ehi", "ehy", "ei", "piu", "più", "hey", "hi", "hello", "hola", "visto", "dato", "siccome"]
    static let allDayWords: Set<String> = ["compleanno", "anniversario", "ferie", "vacanza", "vacanze", "natale", "capodanno", "pasqua", "ferragosto", "onomastico",
                                           "birthday", "anniversary", "holiday", "vacation", "cumpleanos", "festivo", "festa_"]
    static let cancelledPhrases = [" e annullato", " e annullata", " e saltato", " e saltata", " e stato annullato", " e stata annullata", " e cancellato", " e cancellata",
                                   " is cancelled", " is canceled", " salta ", " non c'e piu", " non ce piu"]
    static let connectors: Set<String> = ["e", "and", "y", "dal", "dalla", "dalle", "al", "alla", "alle", "all'", "fino", "from", "to", "until",
                                          "till", "desde", "hasta", "con", "with", "dall'", "dagli", "dai", "fino", "il", "la", "di", "del", "a", "on", "the", "el", "de", "da", "in", "nel", "col", "coi"]
    static let zoneCues: [String] = ["fuso", "fuso orario", "ora locale di", "ora locale", "ora di", "orario di", "time", "timezone", "time zone", "hora de", "horario de", "zona"]
    static let cityZones: [(String, String)] = [
        ("new orleans", "America/Chicago"), ("chicago", "America/Chicago"), ("new york", "America/New_York"), ("nyc", "America/New_York"),
        ("los angeles", "America/Los_Angeles"), ("california", "America/Los_Angeles"), ("miami", "America/New_York"),
        ("roma", "Europe/Rome"), ("rome", "Europe/Rome"), ("italia", "Europe/Rome"), ("italy", "Europe/Rome"), ("milano", "Europe/Rome"),
        ("tokyo", "Asia/Tokyo"), ("tokio", "Asia/Tokyo"), ("pechino", "Asia/Shanghai"), ("dubai", "Asia/Dubai"), ("san francisco", "America/Los_Angeles"),
        ("boston", "America/New_York"), ("houston", "America/Chicago"), ("dallas", "America/Chicago"), ("denver", "America/Denver"),
        ("berlino", "Europe/Berlin"), ("berlin", "Europe/Berlin"), ("lisbona", "Europe/Lisbon"), ("sydney", "Australia/Sydney"),
        ("londra", "Europe/London"), ("london", "Europe/London"), ("madrid", "Europe/Madrid"), ("parigi", "Europe/Paris"), ("paris", "Europe/Paris"),
    ]
    static let fillers: Set<String> = ["avro", "avra", "ho", "ha", "faccio", "fare", "sempre", "anche", "inoltre", "poi", "altro", "tra", "pure",
                                       "america", "will", "have", "anche_", "ancora", "allora", "quindi", "ok", "ciao", "pero", "comunque", "also", "then", "tendre", "tengo", "c'e", "ci", "sara", "saro", "vado", "andro"]
    static let relativeDays: [String: Int] = ["oggi": 0, "today": 0, "hoy": 0, "domani": 1, "tomorrow": 1, "manana": 1, "dmn": 1, "tmrw": 1, "tmr": 1, "domattina": 1,
                                             "dopodomani": 2, "ieri": -1, "yesterday": -1, "ayer": -1]
    static let weekdays: [String: Int] = [
        "domenica": 1, "lunedi": 2, "martedi": 3, "mercoledi": 4, "giovedi": 5, "venerdi": 6, "sabato": 7,
        "sunday": 1, "monday": 2, "tuesday": 3, "wednesday": 4, "thursday": 5, "friday": 6, "saturday": 7,
        "domingo": 1, "lunes": 2, "martes": 3, "miercoles": 4, "jueves": 5, "viernes": 6,
    ]
    static let months: [String: Int] = [
        "gennaio": 1, "febbraio": 2, "marzo": 3, "aprile": 4, "maggio": 5, "giugno": 6, "luglio": 7, "agosto": 8,
        "settembre": 9, "ottobre": 10, "novembre": 11, "dicembre": 12,
        "january": 1, "february": 2, "march": 3, "april": 4, "may": 5, "june": 6, "july": 7, "august": 8,
        "september": 9, "october": 10, "november": 11, "december": 12,
        "jan": 1, "feb": 2, "mar": 3, "apr": 4, "jun": 6, "jul": 7, "aug": 8, "sep": 9, "sept": 9, "oct": 10, "nov": 11, "dec": 12,
        "gen": 1, "giu": 6, "lug": 7, "ago": 8, "set": 9, "ott": 10, "dic": 12,
        "enero": 1, "febrero": 2, "abril": 4, "mayo": 5, "junio": 6, "julio": 7, "agosto_": 8, "septiembre": 9,
        "octubre": 10, "noviembre": 11, "diciembre": 12,
    ]
    static let numberWords: [String: Int] = [
        "una": 1, "uno": 1, "un": 1, "one": 1, "due": 2, "two": 2, "dos": 2, "tre": 3, "three": 3, "tres": 3,
        "quattro": 4, "four": 4, "cuatro": 4, "cinque": 5, "five": 5, "cinco": 5, "sei": 6, "six": 6, "seis": 6,
        "sette": 7, "seven": 7, "siete": 7, "otto": 8, "eight": 8, "ocho": 8, "nove": 9, "nine": 9, "nueve": 9,
        "dieci": 10, "ten": 10, "diez": 10, "undici": 11, "eleven": 11, "dodici": 12, "twelve": 12,
        "quindici": 15, "fifteen": 15, "venti": 20, "twenty": 20, "trenta": 30, "thirty": 30, "quaranta": 40, "forty": 40,
        "quarantacinque": 45, "novanta": 90,
    ]
    static let namedTimes: [String: LocalCommand.TimeOfDay] = [
        "mezzogiorno": .init(hour: 12, minute: 0), "noon": .init(hour: 12, minute: 0), "mediodia": .init(hour: 12, minute: 0),
        "mezzanotte": .init(hour: 0, minute: 0), "midnight": .init(hour: 0, minute: 0), "medianoche": .init(hour: 0, minute: 0),
    ]
    static let timeMarkers: Set<String> = ["alle", "alla", "all'", "all", "ore", "h", "at", "las", "la", "@", "dalle", "dalla", "from", "desde", "de", "verso", "around", "le", "circa"]
    static let endMarkers: Set<String> = ["alle", "to", "until", "till", "hasta", "fino", "a", "-"]
    static let actionWords: [String: LocalCommand.Action] = [
        "aggiungi": .create, "crea": .create, "creare": .create, "metti": .create, "mettimi": .create, "inserisci": .create, "segna": .create,
        "programma": .create, "pianifica": .create, "prenota": .create, "nuovo": .create, "nuova": .create,
        "add": .create, "create": .create, "schedule": .create, "put": .create, "book": .create, "plan": .create,
        "agrega": .create, "anade": .create, "pon": .create, "programa": .create,
        "sposta": .move, "spostare": .move, "spostami": .move, "rimanda": .move, "anticipa": .move, "posticipa": .move, "cambia": .move,
        "move": .move, "reschedule": .move, "postpone": .move, "push": .move, "mueve": .move, "cambia_": .move, "pasa": .move,
        "cancellalo": .delete, "cancellala": .delete, "eliminalo": .delete, "eliminala": .delete, "toglilo": .delete, "toglila": .delete, "rimuovilo": .delete, "rimuovila": .delete,
        "aggiornalo": .move, "aggiornala": .move, "spostalo": .move, "spostala": .move,
        "cancella": .delete, "elimina": .delete, "rimuovi": .delete, "togli": .delete, "annulla": .delete, "cancellare": .delete,
        "delete": .delete, "remove": .delete, "cancel": .delete, "borra": .delete, "quita": .delete,
        "completa": .complete, "completato": .complete, "completata": .complete, "finito": .complete, "complete": .complete,
        "finished": .complete, "termina": .complete, "spunta": .complete, "check": .complete,
    ]
    static let listPhrases = ["ho qualcosa", "ho impegni", "sono libero", "sono libera", "sono occupato", "sono occupata", "a che ora e", "a che ora ho", "quando ho",
                              "quando e", "am i free", "do i have anything", "what time is", "when is", "tengo algo", "estoy libre", "cosa ho", "che ho", "cosa c'e", "che c'e", "impegni", "agenda", "cosa devo fare", "what do i have",
                              "what's on", "whats on", "show me", "mostrami", "elenca", "que tengo", "my day", "la mia giornata", "programma di oggi", "programma di domani"]
    static let undoPhrases = ["annulla l'ultima", "annulla l'ultimo", "annulla ultima", "undo"]
    static let undoExact: Set<String> = ["annulla", "annullalo", "undo", "undo that", "annulla tutto", "torna indietro", "deshacer", "deshaz"]
    static let affirmatives: Set<String> = ["si", "yes", "ok", "okay", "va bene", "salva comunque", "save anyway", "confermo", "certo", "dale",
                                            "si salva", "yes save", "si grazie", "procedi", "vai", "sure", "conferma", "si salvalo", "si salvalo comunque", "salvalo comunque",
                                            "salvalo", "si mettilo", "si mettilo comunque", "si spostalo", "si spostalo comunque", "si vai", "ok vai", "ok salva", "yes please",
                                            "si per favore", "si dai", "si va bene", "ok va bene", "certo salvalo", "si confermo"]
    static let negatives: Set<String> = ["no", "no grazie", "lascia stare", "never mind", "cancel that", "non salvare", "dont", "don't"]
    static let kindWords: [String: ActivityKind] = [
        "ricordami": .reminder, "ricorda": .reminder, "ricordamelo": .reminder, "ricordarmi": .reminder, "avvisami": .reminder, "promemoria": .reminder, "remind": .reminder, "reminder": .reminder, "recuerdame": .reminder,
        "sveglia": .alarm, "svegliami": .alarm, "alarm": .alarm, "wake": .alarm, "despiertame": .alarm, "alarma": .alarm,
        "scadenza": .deadline, "deadline": .deadline, "entro": .deadline, "due": .deadline,
        "task": .task, "todo": .task, "compito": .task, "devo": .task, "tarea": .task,
    ]
    static let kindConsumed: Set<String> = ["ricordamelo", "ricordarmi", "avvisami", "ricordami", "ricorda", "promemoria", "remind", "reminder", "recuerdame", "svegliami", "wake",
                                            "despiertame", "alarm", "sveglia", "alarma", "scadenza", "deadline", "task", "todo", "devo"]
    static let categoryKeywords: [String: String] = [
        "palestra": "Gym", "gym": "Gym", "gimnasio": "Gym", "pesi": "Gym",
        "allenamento": "Training", "training": "Training", "entrenamiento": "Training", "corsa": "Training", "run": "Training", "running": "Training", "partita": "Training",
        "lezione": "University", "universita": "University", "esame": "University", "class": "University", "lecture": "University", "exam": "University",
        "clase": "University", "university": "University", "studiare": "University", "study": "University", "studio": "University",
        "tesina": "Assignments", "assignment": "Assignments", "homework": "Assignments", "consegna": "Assignments", "compiti": "Assignments", "paper": "Assignments", "essay": "Assignments",
        "lavoro": "Work", "work": "Work", "riunione": "Work", "meeting": "Work", "trabajo": "Work", "turno": "Work", "shift": "Work",
        "pranzo": "Meals", "cena": "Meals", "colazione": "Meals", "lunch": "Meals", "dinner": "Meals", "breakfast": "Meals", "comida": "Meals",
        "dottore": "Appointments", "medico": "Appointments", "dentista": "Appointments", "appuntamento": "Appointments", "doctor": "Appointments",
        "dentist": "Appointments", "appointment": "Appointments", "barbiere": "Appointments", "haircut": "Appointments", "parrucchiere": "Appointments", "cita": "Appointments",
    ]
    static let stopwords: Set<String> = ["il", "lo", "la", "i", "gli", "le", "l'", "un", "una", "uno", "un'", "di", "del", "della", "dello", "dell'",
                                         "al", "alla", "allo", "all'", "a", "per", "da", "dal", "dalla", "in", "nel", "nella", "e", "che", "mi", "me", "my", "the",
                                         "an", "to", "at", "on", "for", "of", "and", "el", "los", "las", "de", "por", "con_", "please", "per favore", "favore",
                                         "grazie", "thanks", "pls", "mio", "mia", "miei", "mie", "come", "as", "is", "it", "i'm", "ho", "have", "una_", "y", "su"]
}

// MARK: Several requests in one message

extension RuleBasedParser {
    /// Splits a message that holds several requests ("domani palestra alle 9 e venerdì cena alle 20",
    /// "cancella il dentista e metti palestra venerdì alle 15") into one command each. Missing day, kind,
    /// time zone and date range are taken from the request before. A message with one request gives one command,
    /// exactly what `parse` gives.
    public static func parseAll(_ text: String, now: Date, timeZone: TimeZone, categories: [ActivityCategory] = [],
                                fallbackLanguage: String = "en") -> [LocalCommand] {
        func one(_ t: String) -> LocalCommand { parse(t, now: now, timeZone: timeZone, categories: categories, fallbackLanguage: fallbackLanguage) }
        var body = text
        // "Queste sono le mie lezioni: …": a lead-in before a colon that says nothing on its own.
        if let colon = body.firstIndex(of: ":"), body.distance(from: body.startIndex, to: colon) > 0 {
            let before = body[..<colon]
            let after = body[body.index(after: colon)...]
            let lead = one(String(before))
            let leadWords = tokenize(String(before)).map(\.folded)
            if !(before.last?.isNumber ?? false), !(after.first?.isNumber ?? false), !lead.hasWhen, lead.kind == nil, lead.action != .complete,
               !leadWords.contains(where: { actionWords[$0] != nil }), after.count > 8 {
                body = String(after)
            }
        }
        let whole = one(body)
        if [.confirm, .decline, .undo, .list].contains(whole.action) { return [one(text)] }

        // Cut at separators, longest first so " e poi " wins over " e ".
        let separators = [";", ", e poi ", " e poi ", ", poi ", " poi ", ", e ", ", ", " e ", " and then ", ", and ", " and ", " y luego ", " y "]
        var segments: [String] = []
        var rest = Substring(body)
        while !rest.isEmpty {
            var best: (Range<Substring.Index>, String)?
            for sep in separators {
                if let r = rest.range(of: sep, options: .caseInsensitive), best == nil || r.lowerBound < best!.0.lowerBound
                    || (r.lowerBound == best!.0.lowerBound && sep.count > best!.1.count) {
                    best = (r, sep)
                }
            }
            guard let (range, _) = best else { segments.append(String(rest)); break }
            segments.append(String(rest[..<range.lowerBound]))
            rest = rest[range.upperBound...]
        }
        segments = segments.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard segments.count > 1 else { return [whole] }

        func stands(_ c: LocalCommand) -> Bool {
            switch c.action {
            case .move, .delete, .complete: return !c.target.isEmpty
            case .create:
                guard !c.title.isEmpty else { return false }
                if c.time != nil || !c.weekdays.isEmpty { return true }
                if let kind = c.kind { return kind != .event && kind != .reminder && kind != .alarm }
                return false
            default: return false
            }
        }
        func onlyWhen(_ c: LocalCommand) -> Bool { c.title.isEmpty && c.target.isEmpty && (c.hasWhen || !c.weekdays.isEmpty) }
        let contextLeads = ["visto che", "dato che", "siccome", "considerato che", "since ", "given that"]

        // Group segments: a piece that cannot stand alone joins its neighbour.
        var groups: [String] = []
        var context: [String] = []
        var i = 0
        while i < segments.count {
            var current = segments[i]
            let parsed = one(current)
            if !stands(parsed) {
                let nextStands = i + 1 < segments.count && stands(one(segments[i + 1]))
                if (onlyWhen(parsed) || groups.isEmpty) && i + 1 < segments.count && (nextStands || groups.isEmpty) {
                    segments[i + 1] = current + (onlyWhen(parsed) ? " e " : ", ") + segments[i + 1]
                    i += 1; continue
                }
                // "calcetto domani alle 21 e poi venerdì alle 21 di nuovo": a second time for the same thing.
                if onlyWhen(parsed), parsed.time != nil, let last = groups.last, case let p = one(last), p.action == .create, p.time != nil, !p.title.isEmpty {
                    var again = current
                    for phrase in [" di nuovo", " ancora", " again", " de nuevo", " anche"] {
                        if let r = again.range(of: phrase, options: [.caseInsensitive, .diacriticInsensitive]) { again.removeSubrange(r) }
                    }
                    groups.append(p.title + " " + again); i += 1; continue
                }
                if let last = groups.popLast() { current = last + (onlyWhen(parsed) ? " e " : ", ") + current }
                groups.append(current); i += 1; continue
            }
            if groups.last.map({ !stands(one($0)) }) == true, let last = groups.popLast() { current = last + ", " + current }
            groups.append(current); i += 1
        }
        // "Visto che venerdì ho il dentista alle 15, …": that part only gives the day.
        groups = groups.filter { g in
            if contextLeads.contains(where: { fold(g).hasPrefix($0) }) { context.append(g); return false }
            return true
        }
        guard groups.count > 1 || !context.isEmpty else { return [whole] }

        var commands: [LocalCommand] = []
        var previous: LocalCommand? = context.last.map(one)
        for g in groups {
            var text = g
            var dayAfter = false
            for phrase in ["il giorno dopo", "il giorno seguente", "the day after", "the next day", "el dia siguiente"] where fold(text).contains(phrase) {
                if let r = text.range(of: phrase, options: [.caseInsensitive, .diacriticInsensitive]) { text.removeSubrange(r); dayAfter = true }
            }
            var c = one(text)
            if let p = previous {
                if dayAfter, let d = p.date { c.date = d.adding(days: 1) }
                if c.action == .create, c.date == nil, c.weekdays.isEmpty { c.date = p.date ?? p.newDate }
                if c.action == .create, c.kind == nil, [.reminder, .alarm].contains(p.kind), c.title.count < 60,
                   let first = tokenize(text).first?.folded, timeMarkers.contains(first) || first == "e" || first == "di" { c.kind = p.kind }
                if c.action == .create, c.weekdays.isEmpty, !p.weekdays.isEmpty {
                    let words = tokenize(text).map(\.folded)
                    for (k, w) in words.enumerated() where k > 0 && ["il", "la", "i", "le", "ogni"].contains(words[k - 1]) {
                        if let day = weekdays[w] { c.weekdays.insert(day) }
                    }
                }
                if c.timeZoneID == nil, !c.weekdays.isEmpty, !p.weekdays.isEmpty { c.timeZoneID = p.timeZoneID }
                if !c.weekdays.isEmpty, c.repeatFrom == nil, c.repeatUntil == nil, !p.weekdays.isEmpty { c.repeatFrom = p.repeatFrom; c.repeatUntil = p.repeatUntil }
                c.language = p.language
            }
            commands.append(c)
            previous = c
        }
        return commands.isEmpty ? [whole] : commands
    }
}
