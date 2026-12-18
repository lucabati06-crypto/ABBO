import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Understands chat messages with a free AI model running on this Mac through Ollama (http://localhost:11434).
/// No key, no cost, works offline. The rule parser stays as the fallback and keeps the exact dates and times it finds.
public struct LocalModelInterpreter: Sendable {
    public var model: String
    public var endpoint: URL
    public var timeout: TimeInterval

    public init(model: String = "qwen3.5:4b", endpoint: URL = URL(string: "http://127.0.0.1:11434")!, timeout: TimeInterval = 60) {
        self.model = model
        self.endpoint = endpoint
        self.timeout = timeout
    }

    /// True when Ollama answers and has the model.
    public func isAvailable() async -> Bool {
        var request = URLRequest(url: endpoint.appendingPathComponent("api/tags"))
        request.timeoutInterval = 2
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let tags = try? JSONDecoder().decode(Tags.self, from: data) else { return false }
        return tags.models.contains { $0.name == model || $0.name == model + ":latest" }
    }

    /// Loads the model and reads the fixed instructions once, so the first real message is quick.
    public func warmUp(categories: [ActivityCategory] = []) async {
        let body: [String: Any] = [
            "model": model, "stream": false, "think": false, "keep_alive": "2h",
            "options": ["temperature": 0, "num_ctx": 8192, "num_predict": 1],
            "messages": [["role": "system", "content": Self.instructions(categories: categories.map(\.name))], ["role": "user", "content": "ok"]],
        ]
        var request = URLRequest(url: endpoint.appendingPathComponent("api/chat"))
        request.httpMethod = "POST"
        request.timeoutInterval = 120
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)
        _ = try? await URLSession.shared.data(for: request)
    }

    /// False when the rules surely understood the message, so the model (a few seconds) is not needed:
    /// a clean short title with its time, a known item to move or delete, a question, a yes or no.
    public static func needsModel(_ rules: [LocalCommand]) -> Bool {
        rules.contains { c in
            switch c.action {
            case .unknown, .tooComplex: return true
            case .confirm, .decline, .undo, .list: return false
            case .move, .delete, .complete:
                return c.target.isEmpty || c.target.split(separator: " ").count > 3
            case .create:
                if c.title.isEmpty || leftovers(in: c.title) || c.title.split(separator: " ").count > 4 { return true }
                return c.time == nil && !c.repeats && (c.kind == nil || c.kind == .event)
            }
        }
    }

    /// The requests in `text`, or nil when the model is not reachable or answers nonsense.
    public func interpret(_ text: String, now: Date, timeZone: TimeZone, categories: [ActivityCategory],
                          existingTitles: [String] = [], fallbackLanguage: String = "en") async -> [LocalCommand]? {
        // The long instructions never change, so Ollama keeps them processed between messages; only the short context below is new.
        let prompt = Self.instructions(categories: categories.map(\.name))
        let message = Self.context(now: now, timeZone: timeZone, existingTitles: existingTitles) + "\n\nMessage: " + text
        let body: [String: Any] = [
            "model": model,
            "stream": false,
            "think": false,
            "keep_alive": "2h",
            "format": "json",
            "options": ["temperature": 0, "num_ctx": 8192, "num_predict": 400],
            "messages": [["role": "system", "content": prompt], ["role": "user", "content": message]],
        ]
        var request = URLRequest(url: endpoint.appendingPathComponent("api/chat"))
        request.httpMethod = "POST"
        request.timeoutInterval = timeout
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        guard let payload = try? JSONSerialization.data(withJSONObject: body) else { return nil }
        request.httpBody = payload
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let chat = try? JSONDecoder().decode(ChatResponse.self, from: data),
              let content = chat.message.content.data(using: .utf8),
              let output = try? JSONDecoder().decode(Output.self, from: content) else { return nil }
        if ProcessInfo.processInfo.environment["ABBO_MODEL_DEBUG"] != nil { print("model raw:", chat.message.content, chat.prompt_eval_count ?? 0, (chat.prompt_eval_duration ?? 0) / 1_000_000, chat.eval_count ?? 0, (chat.eval_duration ?? 0) / 1_000_000) }
        let language = RuleBasedParser.detectLanguage(RuleBasedParser.tokenize(text).map(\.folded), fallback: fallbackLanguage)
        let commands = output.requests.compactMap { Self.command(from: $0, language: language, categories: categories) }
        return commands.isEmpty ? nil : commands
    }

    // MARK: Prompt

    /// Today, the next days and what is in the calendar: short, and sent with each message.
    static func context(now: Date, timeZone: TimeZone, existingTitles: [String]) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let english = DateFormatter()
        english.locale = Locale(identifier: "en_US_POSIX")
        english.timeZone = timeZone
        english.dateFormat = "EEEE yyyy-MM-dd"
        let clock = DateFormatter()
        clock.locale = Locale(identifier: "en_US_POSIX")
        clock.timeZone = timeZone
        clock.dateFormat = "HH:mm"
        let italian = DateFormatter()
        italian.locale = Locale(identifier: "it_IT")
        italian.timeZone = timeZone
        italian.dateFormat = "EEEE"
        let days = (0..<10).compactMap { calendar.date(byAdding: .day, value: $0, to: now) }.enumerated().map { i, d in
            let label = i == 0 ? "today" : i == 1 ? "tomorrow" : i == 2 ? "day after tomorrow" : i < 8 ? "this coming" : "the week after"
            return "\(english.string(from: d)) (\(italian.string(from: d)), \(label))"
        }
        let existing = existingTitles.isEmpty ? "" : "\nAlready saved: \(existingTitles.prefix(25).joined(separator: "; "))."
        return "Now: \(english.string(from: now)) \(clock.string(from: now)), time zone \(timeZone.identifier).\nNext days:\n" + days.joined(separator: "\n") + existing
    }

    /// What the model must do. The same for every message.
    static func instructions(categories: [String]) -> String {
        return """
        You turn one chat message for a personal calendar app into calendar requests. Never answer the user, only fill the JSON.
        Answer with JSON only: {"requests":[{...}, ...]}. In each request write "action" first, then only the fields that apply, in this order:
        kind, title, target, date, time, endTime, durationMinutes, newDate, newTime, repeat, weekdays, interval, monthOrdinal, monthDay, repeatFrom, repeatUntil, timeZone, reminderMinutesBefore, category, wholeSeries.
        Always write date and time when the message gives them. Leave out fields that are empty.
        Before the message you get "Now", a calendar of the next days (a weekday name alone means its first date there after today) and the items already saved.
        The user writes Italian, English or Spanish, often informally, with typos and abbreviations.

        One message can hold several requests ("domani alle 10 dentista e alle 16 parrucchiere" = two creates). Put each in "requests", in order.
        action: create = add something new; move = change the day or time of something that exists ("sposta", "rimanda", "anticipa", "è stato spostato", "metti X alle 20" when X exists);
        delete = remove ("cancella", "togli", "non c'è più", "è annullato", "salta"); complete = mark done ("fatto", "ho comprato il latte");
        list = the user asks what they have; undo = undo the last change; confirm = yes; decline = no; unknown = chit-chat or questions not about the calendar.
        kind (create only): reminder = "ricordami/remind me" with a time; alarm = "svegliami/wake me"; deadline = due by a date ("entro", "scadenza");
        task = something to do with no time; allDay = birthday, holiday, trip days with no time; event = everything else.
        title: short, in the user's language, capitalised, no date/time/repeat words and no chatter ("me lo segni", "ciao ABBO", "ricordami di"). For a reminder keep the verb: "Chiamare mamma".
        target (move/delete/complete): the few words naming the existing item, e.g. "dentista", "cena con Marco".
        date/newDate: YYYY-MM-DD or "". time/endTime/newTime: HH:mm 24h or "". "alle 6" in the morning context stays 06:00; "stasera alle 9" = 21:00; "pomeriggio alle 4" = 16:00.
        durationMinutes: only if said ("per un'ora" = 60, "un'ora e mezza" = 90), else 0.
        Repeats: repeat = "none", "weekly", "daily" or "monthly". weekdays: e.g. ["mon","wed"] for weekly ("da lunedì a venerdì" = mon..fri; "ogni giorno" = daily).
        interval: 2 for "ogni due settimane", "ogni secondo sabato", "settimane alterne", "ogni 2 giorni"; else 1.
        monthOrdinal: for "il primo giovedì del mese" 1, "l'ultimo venerdì" -1, else 0 (then weekdays holds that weekday). monthDay: "il 5 di ogni mese" = 5, else 0.
        repeatFrom/repeatUntil: YYYY-MM-DD of "dal … al …", "fino al …", else "".
        timeZone: IANA zone only if the user names one ("fuso di New Orleans" = America/Chicago, New York = America/New_York, ora italiana = Europe/Rome), else "".
        reminderMinutesBefore: "avvisami mezz'ora prima" = 30, "il giorno prima" = 1440, else 0.
        category: one of \(categories.joined(separator: ", ")), or "".
        wholeSeries: true only if every occurrence of a repeating item is meant ("tutte le lezioni").

        Example: "domani ho il parrucchiere alle 4 del pomeriggio" → {"requests":[{"action":"create","title":"Parrucchiere","date":"<tomorrow's date>","time":"16:00"}]}
        Example: "cosa ho venerdì?" → {"requests":[{"action":"list","date":"<Friday's date>"}]}
        Example: "Cancella la palestra di domani e sposta il dentista a sabato alle 10" →
        {"requests":[{"action":"delete","target":"palestra","date":"<tomorrow's date>"},{"action":"move","target":"dentista","newDate":"<Saturday's date>","newTime":"10:00"}]}
        Example: "ho tennis da lunedì a venerdì dalle 6 alle 9 dal 18 gennaio all'8 maggio, fuso di New Orleans" →
        {"requests":[{"action":"create","title":"Tennis","time":"06:00","endTime":"09:00","repeat":"weekly","weekdays":["mon","tue","wed","thu","fri"],"repeatFrom":"2027-01-18","repeatUntil":"2027-05-08","timeZone":"America/Chicago"}]}
        """
    }

    nonisolated(unsafe) static let schema: [String: Any] = {
        let string: [String: Any] = ["type": "string"]
        let integer: [String: Any] = ["type": "integer"]
        let request: [String: Any] = [
            "type": "object",
            "properties": [
                "action": ["type": "string", "enum": ["create", "move", "delete", "complete", "list", "undo", "confirm", "decline", "unknown"]],
                "kind": ["type": "string", "enum": ["event", "task", "deadline", "reminder", "alarm", "allDay"]],
                "title": string, "target": string, "date": string, "time": string, "endTime": string, "durationMinutes": integer,
                "newDate": string, "newTime": string,
                "repeat": ["type": "string", "enum": ["none", "weekly", "daily", "monthly"]],
                "weekdays": ["type": "array", "items": ["type": "string", "enum": ["mon", "tue", "wed", "thu", "fri", "sat", "sun"]]],
                "interval": integer, "monthOrdinal": integer, "monthDay": integer,
                "repeatFrom": string, "repeatUntil": string, "timeZone": string, "reminderMinutesBefore": integer,
                "category": string, "wholeSeries": ["type": "boolean"],
            ],
            "required": ["action"],
        ]
        return ["type": "object", "properties": ["requests": ["type": "array", "items": request]], "required": ["requests"]]
    }()

    // MARK: Output

    struct Tags: Decodable { struct Model: Decodable { let name: String }; let models: [Model] }
    struct ChatResponse: Decodable {
        struct Message: Decodable { let content: String }
        let message: Message
        let prompt_eval_count: Int?
        let eval_count: Int?
        let prompt_eval_duration: Int?
        let eval_duration: Int?
    }
    struct Output: Decodable { let requests: [Request] }
    struct Request: Decodable {
        var action: String
        var kind: String?
        var title: String?
        var target: String?
        var date: String?
        var time: String?
        var endTime: String?
        var durationMinutes: Int?
        var newDate: String?
        var newTime: String?
        var `repeat`: String?
        var weekdays: [String]?
        var interval: Int?
        var monthOrdinal: Int?
        var monthDay: Int?
        var repeatFrom: String?
        var repeatUntil: String?
        var timeZone: String?
        var reminderMinutesBefore: Int?
        var category: String?
        var wholeSeries: Bool?
    }

    static func command(from r: Request, language: String, categories: [ActivityCategory]) -> LocalCommand? {
        guard let action = LocalCommand.Action(rawValue: r.action) else { return nil }
        var c = LocalCommand(action: action, language: language)
        if action == .create {
            switch r.kind {
            case "task": c.kind = .task
            case "deadline": c.kind = .deadline
            case "reminder": c.kind = .reminder
            case "alarm": c.kind = .alarm
            case "allDay": c.kind = .allDayEvent
            default: c.kind = nil
            }
        }
        let title = (r.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        c.title = title.isEmpty ? "" : title.prefix(1).uppercased() + title.dropFirst()
        c.target = (r.target ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        c.date = day(r.date)
        c.time = time(r.time)
        c.endTime = time(r.endTime)
        if let minutes = r.durationMinutes, minutes > 0, minutes <= 24 * 60 { c.durationMinutes = minutes }
        c.newDate = day(r.newDate)
        c.newTime = time(r.newTime)
        // "la palestra di domani falla alle 19": small models often put the new time in "time".
        if action == .move, c.newTime == nil, c.newDate == nil, c.time != nil { c.newTime = c.time; c.time = nil }
        if let name = r.category, let match = categories.first(where: { $0.name.lowercased() == name.lowercased() }) { c.categoryName = match.name }
        c.wholeSeries = r.wholeSeries ?? false
        if let minutes = r.reminderMinutesBefore, minutes > 0 { c.reminderMinutesBefore = minutes }
        if let zone = r.timeZone, !zone.isEmpty, TimeZone(identifier: zone) != nil { c.timeZoneID = zone }
        let map = ["sun": 1, "mon": 2, "tue": 3, "wed": 4, "thu": 5, "fri": 6, "sat": 7]
        let weekdays = Set((r.weekdays ?? []).compactMap { map[$0] })
        let interval = max(1, min(12, r.interval ?? 1))
        if action == .create {
            switch r.repeat {
            case "weekly":
                c.weekdays = weekdays
                c.repeatInterval = interval
            case "daily":
                c.rhythm = .daily
                c.weekdays = Set(1...7)
                c.repeatInterval = interval
            case "monthly":
                c.rhythm = .monthly
                c.repeatInterval = interval
                if let o = r.monthOrdinal, o != 0, (-1...4).contains(o), !weekdays.isEmpty { c.monthOrdinal = o; c.weekdays = weekdays }
                if let d = r.monthDay, (1...31).contains(d) { c.monthDay = d }
            default:
                break
            }
            if c.repeats {
                c.repeatFrom = day(r.repeatFrom)
                c.repeatUntil = day(r.repeatUntil)
            }
        }
        if action == .list, c.date == nil { c.listDays = 1 }
        return c
    }

    static func day(_ text: String?) -> LocalDate? {
        guard let text, let range = text.range(of: #"\d{4}-\d{2}-\d{2}"#, options: .regularExpression) else { return nil }
        let parts = text[range].split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3, (2000...2100).contains(parts[0]), (1...12).contains(parts[1]), (1...31).contains(parts[2]) else { return nil }
        return LocalDate(year: parts[0], month: parts[1], day: parts[2])
    }

    static func time(_ text: String?) -> LocalCommand.TimeOfDay? {
        guard let text, let range = text.range(of: #"\d{1,2}:\d{2}"#, options: .regularExpression) else { return nil }
        let parts = text[range].split(separator: ":").compactMap { Int($0) }
        guard parts.count == 2, (0...23).contains(parts[0]), (0...59).contains(parts[1]) else { return nil }
        return .init(hour: parts[0], minute: parts[1])
    }
}

extension LocalModelInterpreter {
    /// Puts the model's reading and the rule parser's together. The rules are exact when they understood the message;
    /// the model takes over where the rules gave up or left words they could not place (a date, a weekday) in the title.
    public static func combine(rules: [LocalCommand], model: [LocalCommand]?, existingTitles: [String] = []) -> [LocalCommand] {
        guard let model, !model.isEmpty else { return rules }
        let certain: Set<LocalCommand.Action> = [.confirm, .decline, .undo]
        if rules.count == 1, certain.contains(rules[0].action) { return rules }
        let gaveUp: Set<LocalCommand.Action> = [.unknown, .tooComplex]
        let rulesGaveUp = rules.contains { gaveUp.contains($0.action) }
        guard rules.count == model.count else { return rulesGaveUp ? model.map { with($0, language: rules[0].language) } : rules }
        let titles = existingTitles.map(RuleBasedParser.fold)
        func names(_ target: String) -> Bool {
            let words = RuleBasedParser.fold(target).split(separator: " ").map(String.init).filter { $0.count >= 3 && !RuleBasedParser.stopwords.contains($0) }
            return !words.isEmpty && titles.contains { title in words.allSatisfy { title.contains($0) || title.contains(String($0.dropLast())) } }
        }
        return zip(rules, model).map { r, m in
            if gaveUp.contains(r.action) { return with(m, language: r.language) }
            if r.action != m.action {
                // "La cena con Marco l'abbiamo spostata a domenica": the model sees a change to something that exists.
                if r.action == .create, [.move, .delete, .complete].contains(m.action), names(m.target),
                   leftovers(in: r.title) || r.title.split(separator: " ").count >= 4 {
                    var c = with(m, language: r.language)
                    if m.action == .move { c.newDate = c.newDate ?? r.date; c.newTime = c.newTime ?? r.time }
                    return c
                }
                return r
            }
            // Words the rules could not place ended up in the title: "23 sera ceno dai nonni", "Riunone di lavoro mercoeldì".
            if r.action == .create, leftovers(in: r.title) {
                var c = with(m, language: r.language)
                c.categoryName = r.categoryName ?? m.categoryName
                if c.kind == nil { c.kind = r.kind }
                return c
            }
            var c = r
            if c.title.isEmpty { c.title = m.title }
            if [.move, .delete, .complete].contains(r.action), !names(r.target), names(m.target) { c.target = m.target }
            c.date = r.date ?? m.date
            c.time = r.time ?? m.time
            c.endTime = r.endTime ?? m.endTime
            c.newDate = r.newDate ?? m.newDate
            c.newTime = r.newTime ?? m.newTime
            c.durationMinutes = r.durationMinutes ?? m.durationMinutes
            c.timeZoneID = r.timeZoneID ?? m.timeZoneID
            c.reminderMinutesBefore = r.reminderMinutesBefore ?? m.reminderMinutesBefore
            if !r.repeats, m.repeats, r.action == .create {
                c.weekdays = m.weekdays; c.rhythm = m.rhythm; c.repeatInterval = m.repeatInterval
                c.monthOrdinal = m.monthOrdinal; c.monthDay = m.monthDay
                c.repeatFrom = m.repeatFrom; c.repeatUntil = m.repeatUntil
            }
            return c
        }
    }

    private static func with(_ c: LocalCommand, language: String) -> LocalCommand {
        var c = c
        c.language = language
        return c
    }

    /// True when a rule-made title still holds a number, a weekday or a month: the rules missed part of the date.
    static func leftovers(in title: String) -> Bool {
        let words = RuleBasedParser.tokenize(title).map(\.folded)
        return words.contains { word in
            word.contains(where: \.isNumber) || RuleBasedParser.weekdays[word] != nil || RuleBasedParser.months[word] != nil
                || RuleBasedParser.relativeDays[word] != nil
        } || title.count > 45
    }
}
