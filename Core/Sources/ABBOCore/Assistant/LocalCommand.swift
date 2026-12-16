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

        // Dates, times and durations, marking the words they use.
        var dates: [LocalDate] = []
        var times: [(LocalCommand.TimeOfDay, isEnd: Bool)] = []
        var timeAt: [Int] = []
        var explicitDates: [LocalDate] = []
        var weekdaySet: Set<Int> = []
        var weekdayRange = false
        var index = 0
        while index < tokens.count {
            let word = tokens[index].folded
            let next = index + 1 < tokens.count ? tokens[index + 1].folded : ""

            if let offset = relativeDays[word] {
                dates.append(today.adding(days: offset)); tokens[index].used = true
            } else if word == "tra" || word == "in" || word == "fra" || word == "dentro", let n = number(next),
                      index + 2 < tokens.count, ["giorni", "giorno", "days", "day", "dias", "dia"].contains(tokens[index + 2].folded) {
                dates.append(today.adding(days: n)); markUsed(&tokens, index...(index + 2))
            } else if let weekday = weekdays[word] {
                let prior = index > 0 ? tokens[index - 1].folded : ""
                let forceNext = ["prossimo", "prossima", "next", "proximo", "proxima"].contains(prior) || ["prossimo", "prossima", "next", "proximo"].contains(next)
                dates.append(nextWeekday(weekday, from: now, calendar: calendar, forceNextWeek: forceNext, timeZone: timeZone))
                weekdaySet.insert(weekday)
                tokens[index].used = true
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
                times.append((fixed, false)); timeAt.append(index); tokens[index].used = true
            } else if timeMarkers.contains(word) || endMarkers.contains(word), !looksLikeDate(tokens, at: index + 1),
                      let time = parseTime(next, following: index + 2 < tokens.count ? tokens[index + 2].folded : "") {
                let isEnd = endMarkers.contains(word) && times.last.map { !$0.isEnd } == true
                times.append((time.0, isEnd)); timeAt.append(index)
                markUsed(&tokens, index...(index + 1 + time.1))
            } else if let range = timeRange(word) {
                times.append((range.0, false)); times.append((range.1, true)); timeAt += [index, index]; tokens[index].used = true
            } else if word.contains(":") || word.hasSuffix("am") || word.hasSuffix("pm"), let time = parseTime(word, following: next) {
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
                if times.isEmpty { times.append((.init(hour: 20, minute: 0), false)); timeAt.append(index) }
            } else if word == "stamattina" || word == "this" && next == "morning" {
                dates.append(today); tokens[index].used = true
            }
            index += 1
        }

        // "di mattina", "di sera", "in the evening" after a time.
        for i in tokens.indices where !tokens[i].used {
            let word = tokens[i].folded
            let isMorning = ["mattina", "mattino", "morning", "manana_"].contains(word)
            let isLater = ["pomeriggio", "sera", "afternoon", "evening", "tarde", "noche"].contains(word)
            guard isMorning || isLater, let last = timeAt.lastIndex(where: { $0 < i }), i - timeAt[last] <= 3 else { continue }
            tokens[i].used = true
            for j in max(0, i - 2)..<i where ["di", "del", "della", "in", "the", "de", "la"].contains(tokens[j].folded) { tokens[j].used = true }
            if isLater {
                for k in timeAt.indices where timeAt[k] == timeAt[last] && times[k].0.hour < 12 { times[k].0.hour += 12 }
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

        // Day sets: every day, weekdays, weekend.
        var daySetCue = weekdayRange
        let everyDayPhrases = [" ogni giorno ", " tutti i giorni ", " every day ", " everyday ", " daily ", " todos los dias ", " cada dia ",
                               " ogni mattina ", " ogni sera ", " every morning ", " every evening ", " ogni pomeriggio "]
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
            for i in tokens.indices where ["mattina", "sera", "pomeriggio", "morning", "evening"].contains(tokens[i].folded) && i > 0 && tokens[i - 1].folded == "ogni" {
                tokens[i].used = true
            }
        }

        // Time zone ("con il fuso di New Orleans", "New York time").
        if zoneCues.contains(where: { joined.contains(" \($0) ") }) {
            for (city, zone) in cityZones where joined.contains(" \(city) ") {
                command.timeZoneID = zone
                let parts = city.split(separator: " ").map(String.init)
                for i in tokens.indices where i + parts.count <= tokens.count && Array(tokens[i..<(i + parts.count)].map(\.folded)) == parts {
                    markUsed(&tokens, i..<(i + parts.count))
                }
                for i in tokens.indices where zoneCues.contains(tokens[i].folded) || ["fuso", "orario"].contains(tokens[i].folded) { tokens[i].used = true }
                break
            }
        }

        // Repetition: several weekdays, "ogni lunedì", or a date range.
        let everyCue = joined.contains(" ogni ") || joined.contains(" every ") || joined.contains(" each ") || joined.contains(" cada ") || joined.contains(" tutti i ") || joined.contains(" tutte le ")
        let sortedExplicit = explicitDates.sorted()
        if !weekdaySet.isEmpty, everyCue || daySetCue || weekdaySet.count >= 2 || sortedExplicit.count >= 2 {
            command.weekdays = weekdaySet
            for i in tokens.indices where ["ogni", "every", "each", "cada"].contains(tokens[i].folded) { tokens[i].used = true }
            for i in tokens.indices where ["settimana", "week", "weekly", "settimanale", "semana"].contains(tokens[i].folded) { tokens[i].used = true }
            if let first = sortedExplicit.first, sortedExplicit.count >= 2 {
                command.repeatFrom = first
                command.repeatUntil = sortedExplicit.last
            } else if let only = sortedExplicit.first {
                command.repeatUntil = only
            }
            dates = [command.repeatFrom ?? dates.first ?? today]
        }
        command.allDates = sortedExplicit

        // Action.
        let verb = tokens.firstIndex { !$0.used && actionWords[$0.folded] != nil }
        let listIntent = listPhrases.contains { joined.contains(" \($0) ") }
        if listIntent {
            command.action = .list
            if joined.contains(" settimana ") || joined.contains(" week ") || joined.contains(" semana ") { command.listDays = 7 }
        } else if let verb {
            command.action = actionWords[tokens[verb].folded]!
            tokens[verb].used = true
            if command.action == .complete, verb + 2 < tokens.count, tokens[verb + 1].folded == "come" { markUsed(&tokens, (verb + 1)...(verb + 2)) }
        } else if joined.contains(" ho finito ") || joined.contains(" ho fatto ") || joined.hasSuffix(" fatto ") || joined.hasSuffix(" done ") || joined.hasSuffix(" fatta ") {
            command.action = .complete
            for i in tokens.indices where ["ho", "finito", "fatto", "fatta", "done"].contains(tokens[i].folded) { tokens[i].used = true }
        } else if !dates.isEmpty || !times.isEmpty || command.durationMinutes != nil {
            command.action = .create
        }
        if movePhrases.contains(where: { joined.contains($0) }) {
            command.action = .move
            for i in tokens.indices where ["deve", "andare", "va", "spostata", "spostato", "essere", "ovvero", "cioe", "invece"].contains(tokens[i].folded) { tokens[i].used = true }
        }
        if command.action == .delete, joined.contains(" annulla ") && tokens.filter({ !$0.used && !stopwords.contains($0.folded) }).isEmpty {
            command.action = .undo
        }
        // "Cancel" in Italian (annulla) on its own means undo; "annulla la palestra" means delete.

        // Kind.
        for i in tokens.indices where !tokens[i].used {
            if tokens[i].folded == "due", command.language != "en" { continue }
            if let kind = kindWords[tokens[i].folded] {
                if command.kind == nil { command.kind = kind }
                tokens[i].used = kindConsumed.contains(tokens[i].folded)
                if command.action == .unknown, kind == .reminder || kind == .alarm { command.action = .create }
            }
        }
        if command.action == .unknown, tokens.contains(where: { ["devo", "need", "tengo", "must"].contains($0.folded) }) {
            command.action = .create
            if command.kind == nil { command.kind = .task }
        }
        if command.kind == .deadline, joined.contains(" entro ") || joined.contains(" by ") || joined.contains(" antes ") {
            for i in tokens.indices where ["entro", "by"].contains(tokens[i].folded) { tokens[i].used = true }
        }
        if joined.contains(" tutte ") || joined.contains(" serie ") || joined.contains(" series ") || joined.contains(" sempre ") || joined.contains(" every ") || joined.contains(" all of ") {
            command.wholeSeries = true
            for i in tokens.indices where ["tutte", "serie", "series", "sempre"].contains(tokens[i].folded) { tokens[i].used = true }
        }

        // Category from keywords or names.
        for token in tokens {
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
            command.target = cleaned.joined(separator: " ")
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
            command.date = dates.first
            command.time = times.first { !$0.isEnd }?.0
            command.endTime = times.first { $0.isEnd }?.0
            if command.action == .list, command.date == nil { command.date = today }
            // Drop leading chatter ("ho anche tennis" → "Tennis") and anything after "ricordamelo".
            if let cut = title.firstIndex(where: { cutWords.contains(fold($0)) }) { title = Array(title[..<cut]) }
            while let first = title.first, fillers.contains(fold(first)) || stopwords.contains(fold(first)) { title.removeFirst() }
            title = trimStopwords(title)
            command.title = capitalized(title.joined(separator: " "))
            // "aggiungi di scrivere…", "ricordami di chiamare…": an action to do is a reminder when it has a time, else a task.
            if command.kind == nil, let first = title.first.map(fold), command.language == "it",
               first.count > 4, ["are", "ere", "ire"].contains(String(first.suffix(3))), command.weekdays.isEmpty {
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
        return result
    }

    /// Fixes small typos in the words ABBO relies on ("domaniu" → "domani", "ricodami" → "ricordami").
    static func corrected(_ word: String) -> String {
        guard word.count >= 6, Int(word) == nil, !fuzzyVocabulary.contains(word) else { return word }
        let limit = word.count >= 9 ? 2 : 1
        let matches = fuzzyVocabulary.filter { abs($0.count - word.count) <= limit && ScheduleImport.editDistance($0, word) <= limit }
        return matches.count == 1 ? matches.first! : word
    }

    static let fuzzyVocabulary: Set<String> = {
        var words = Set(relativeDays.keys).union(weekdays.keys).union(actionWords.keys).union(kindWords.keys)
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
        let parts = text.split(whereSeparator: { $0 == ":" || $0 == "." }).map(String.init)
        guard let first = parts.first, var hour = number(first), parts.count <= 2 else { return nil }
        let minute = parts.count == 2 ? Int(parts[1]) ?? -1 : 0
        guard (0...23).contains(hour), (0...59).contains(minute) else { return nil }
        if meridiem == "pm", hour < 12 { hour += 12 }
        if meridiem == "am", hour == 12 { hour = 0 }
        if meridiem.isEmpty, ["sera", "pomeriggio", "evening", "tarde", "noche"].contains(following), hour < 12 { hour += 12; extra = 1 }
        return (.init(hour: hour, minute: minute), extra)
    }

    static func timeRange(_ word: String) -> (LocalCommand.TimeOfDay, LocalCommand.TimeOfDay)? {
        let parts = word.split(separator: "-").map(String.init)
        guard parts.count == 2, let start = parseTime(parts[0], following: ""), let end = parseTime(parts[1], following: ""),
              parts[0].count <= 5, parts[1].count <= 5 else { return nil }
        return (start.0, end.0)
    }

    /// "un'ora", "2 ore", "30 minuti", "1 hour", "half an hour", "90 min", "1h30". Returns minutes and tokens used.
    static func durationAt(_ tokens: [Token], _ index: Int) -> (Int, Int)? {
        let word = tokens[index].folded
        let next = index + 1 < tokens.count ? tokens[index + 1].folded : ""
        let third = index + 2 < tokens.count ? tokens[index + 2].folded : ""
        switch word {
        case "un'ora", "un'oretta": return (60, 1)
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
    static let movePhrases = [" deve andare ", " deve essere spostat", " va spostat", " spostala ", " spostalo ", " spostali ", " spostale ",
                              " anticipala ", " posticipala ", " rimandala ", " rimandalo ", " needs to move ", " should be at ", " move it "]
    static let cutWords: Set<String> = ["ricordamelo", "ricordatelo", "remind", "avvisami", "please", "perfavore"]
    static let connectors: Set<String> = ["e", "and", "y", "dal", "dalla", "dalle", "al", "alla", "alle", "all'", "fino", "from", "to", "until",
                                          "till", "desde", "hasta", "con", "with", "dall'", "dagli", "dai", "fino", "il", "la", "di", "del", "a", "on", "the", "el", "de", "da", "in", "nel"]
    static let zoneCues: [String] = ["fuso", "fuso orario", "ora di", "orario di", "time", "timezone", "time zone", "hora de", "horario de", "zona"]
    static let cityZones: [(String, String)] = [
        ("new orleans", "America/Chicago"), ("chicago", "America/Chicago"), ("new york", "America/New_York"), ("nyc", "America/New_York"),
        ("los angeles", "America/Los_Angeles"), ("california", "America/Los_Angeles"), ("miami", "America/New_York"),
        ("roma", "Europe/Rome"), ("rome", "Europe/Rome"), ("italia", "Europe/Rome"), ("italy", "Europe/Rome"), ("milano", "Europe/Rome"),
        ("londra", "Europe/London"), ("london", "Europe/London"), ("madrid", "Europe/Madrid"), ("parigi", "Europe/Paris"), ("paris", "Europe/Paris"),
    ]
    static let fillers: Set<String> = ["avro", "avra", "ho", "ha", "faccio", "fare", "sempre", "anche", "inoltre", "poi", "altro", "tra", "pure",
                                       "america", "will", "have", "anche_", "ancora", "allora", "quindi", "ok", "ciao", "pero", "comunque", "also", "then", "tendre", "tengo", "c'e", "ci", "sara", "saro", "vado", "andro"]
    static let relativeDays: [String: Int] = ["oggi": 0, "today": 0, "hoy": 0, "domani": 1, "tomorrow": 1, "manana": 1,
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
    static let timeMarkers: Set<String> = ["alle", "alla", "all'", "ore", "at", "las", "la", "@", "dalle", "dalla", "from", "desde", "de", "verso", "around", "le"]
    static let endMarkers: Set<String> = ["alle", "to", "until", "till", "hasta", "fino", "a", "-"]
    static let actionWords: [String: LocalCommand.Action] = [
        "aggiungi": .create, "crea": .create, "creare": .create, "metti": .create, "mettimi": .create, "inserisci": .create, "segna": .create,
        "programma": .create, "pianifica": .create, "prenota": .create, "nuovo": .create, "nuova": .create,
        "add": .create, "create": .create, "schedule": .create, "put": .create, "book": .create, "plan": .create,
        "agrega": .create, "anade": .create, "pon": .create, "programa": .create,
        "sposta": .move, "spostare": .move, "spostami": .move, "rimanda": .move, "anticipa": .move, "posticipa": .move, "cambia": .move,
        "move": .move, "reschedule": .move, "postpone": .move, "push": .move, "mueve": .move, "cambia_": .move, "pasa": .move,
        "cancella": .delete, "elimina": .delete, "rimuovi": .delete, "togli": .delete, "annulla": .delete, "cancellare": .delete,
        "delete": .delete, "remove": .delete, "cancel": .delete, "borra": .delete, "quita": .delete,
        "completa": .complete, "completato": .complete, "completata": .complete, "finito": .complete, "complete": .complete,
        "finished": .complete, "termina": .complete, "spunta": .complete, "check": .complete,
    ]
    static let listPhrases = ["cosa ho", "che ho", "cosa c'e", "che c'e", "impegni", "agenda", "cosa devo fare", "what do i have",
                              "what's on", "whats on", "show me", "mostrami", "elenca", "que tengo", "my day", "la mia giornata", "programma di oggi", "programma di domani"]
    static let undoPhrases = ["annulla l'ultima", "annulla l'ultimo", "annulla ultima", "undo"]
    static let undoExact: Set<String> = ["annulla", "annullalo", "undo", "undo that", "annulla tutto", "torna indietro", "deshacer", "deshaz"]
    static let affirmatives: Set<String> = ["si", "yes", "ok", "okay", "va bene", "salva comunque", "save anyway", "confermo", "certo", "dale",
                                            "si salva", "yes save", "si grazie", "procedi", "vai", "sure", "conferma"]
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
