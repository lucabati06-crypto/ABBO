import Foundation

/// An event read from an iCalendar (.ics) file or feed.
public struct ICSEvent: Hashable, Sendable {
    public var uid: String?
    public var title: String
    public var start: Date?
    public var end: Date?
    public var allDayStart: LocalDate?
    /// Exclusive end day, as in the ICS format.
    public var allDayEndExclusive: LocalDate?
    public var timeZoneID: String
    public var location: String?
    public var details: String?
    public var recurrence: RecurrenceRule?
    public var excludedStarts: [Date]

    /// Converts to an ABBO activity. Text from files is data, never instructions (spec §54).
    public func toActivity(source: ActivitySource, now: Date = Date()) -> Activity {
        if let allDayStart {
            let lastDay = allDayEndExclusive.map { $0.adding(days: -1) }
            return Activity(title: title, kind: .allDayEvent, day: allDayStart,
                            endDay: (lastDay ?? allDayStart) > allDayStart ? lastDay : nil,
                            timeZoneID: timeZoneID, details: details, location: location,
                            source: source, externalID: uid, createdAt: now, updatedAt: now)
        }
        let exceptions = excludedStarts.map {
            RecurrenceException(originalStart: $0, change: .cancelled, recordedAt: now, source: source)
        }
        return Activity(title: title, kind: .event, start: start, end: end, timeZoneID: timeZoneID,
                        details: details, location: location, recurrence: recurrence, exceptions: exceptions,
                        source: source, externalID: uid, createdAt: now, updatedAt: now)
    }
}

public enum ICSParser {
    public static func parse(_ text: String, defaultTimeZone: TimeZone) -> [ICSEvent] {
        let lines = unfold(text)
        var events: [ICSEvent] = []
        var current: [(name: String, params: [String: String], value: String)]?

        for line in lines {
            if line == "BEGIN:VEVENT" {
                current = []
            } else if line == "END:VEVENT" {
                if let props = current, let event = build(props, defaultTimeZone: defaultTimeZone) { events.append(event) }
                current = nil
            } else if current != nil, let property = parseLine(line) {
                current!.append(property)
            }
        }
        return events
    }

    static func unfold(_ text: String) -> [String] {
        var result: [String] = []
        for raw in text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n").components(separatedBy: "\n") {
            if (raw.hasPrefix(" ") || raw.hasPrefix("\t")), !result.isEmpty {
                result[result.count - 1] += raw.dropFirst()
            } else if !raw.isEmpty {
                result.append(raw)
            }
        }
        return result
    }

    static func parseLine(_ line: String) -> (name: String, params: [String: String], value: String)? {
        guard let colon = line.firstIndex(of: ":") else { return nil }
        let head = line[..<colon]
        let value = String(line[line.index(after: colon)...])
        var parts = head.split(separator: ";").map(String.init)
        guard !parts.isEmpty else { return nil }
        let name = parts.removeFirst().uppercased()
        var params: [String: String] = [:]
        for part in parts {
            let pair = part.split(separator: "=", maxSplits: 1).map(String.init)
            if pair.count == 2 { params[pair[0].uppercased()] = pair[1].trimmingCharacters(in: CharacterSet(charactersIn: "\"")) }
        }
        return (name, params, value)
    }

    static func unescape(_ value: String) -> String {
        value.replacingOccurrences(of: "\\n", with: "\n")
            .replacingOccurrences(of: "\\N", with: "\n")
            .replacingOccurrences(of: "\\,", with: ",")
            .replacingOccurrences(of: "\\;", with: ";")
            .replacingOccurrences(of: "\\\\", with: "\\")
    }

    private static func build(_ props: [(name: String, params: [String: String], value: String)], defaultTimeZone: TimeZone) -> ICSEvent? {
        func first(_ name: String) -> (name: String, params: [String: String], value: String)? { props.first { $0.name == name } }
        guard let startProp = first("DTSTART") else { return nil }
        let zone = startProp.params["TZID"].flatMap(TimeZone.init(identifier:)) ?? defaultTimeZone
        var event = ICSEvent(
            uid: first("UID")?.value,
            title: unescape(first("SUMMARY")?.value ?? "Untitled"),
            timeZoneID: zone.identifier,
            location: first("LOCATION").map { unescape($0.value) },
            details: first("DESCRIPTION").map { unescape($0.value) },
            excludedStarts: []
        )

        if startProp.params["VALUE"] == "DATE" || startProp.value.count == 8 {
            event.allDayStart = parseDay(startProp.value)
            event.allDayEndExclusive = first("DTEND").flatMap { parseDay($0.value) }
            return event
        }

        event.start = parseDateTime(startProp.value, zone: zone)
        if let endProp = first("DTEND") {
            let endZone = endProp.params["TZID"].flatMap(TimeZone.init(identifier:)) ?? zone
            event.end = parseDateTime(endProp.value, zone: endZone)
        } else if let duration = first("DURATION").flatMap({ parseDuration($0.value) }), let start = event.start {
            event.end = start.addingTimeInterval(duration)
        }
        if let rule = first("RRULE") {
            event.recurrence = parseRule(rule.value, zone: zone)
        }
        for exdate in props where exdate.name == "EXDATE" {
            let exZone = exdate.params["TZID"].flatMap(TimeZone.init(identifier:)) ?? zone
            event.excludedStarts += exdate.value.split(separator: ",").compactMap { parseDateTime(String($0), zone: exZone) }
        }
        return event.start == nil ? nil : event
    }

    static func parseDay(_ value: String) -> LocalDate? {
        let digits = value.prefix(8)
        guard digits.count == 8, let y = Int(digits.prefix(4)), let m = Int(digits.dropFirst(4).prefix(2)), let d = Int(digits.suffix(2)) else { return nil }
        return LocalDate(year: y, month: m, day: d)
    }

    static func parseDateTime(_ value: String, zone: TimeZone) -> Date? {
        let isUTC = value.hasSuffix("Z")
        let clean = value.replacingOccurrences(of: "Z", with: "")
        let parts = clean.split(separator: "T")
        guard parts.count == 2, let day = parseDay(String(parts[0])) else {
            return parseDay(clean).map { $0.startOfDay(in: zone) }
        }
        let time = parts[1]
        guard time.count >= 4, let h = Int(time.prefix(2)), let min = Int(time.dropFirst(2).prefix(2)) else { return nil }
        let s = time.count >= 6 ? Int(time.dropFirst(4).prefix(2)) ?? 0 : 0
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = isUTC ? TimeZone(identifier: "UTC")! : zone
        return calendar.date(from: DateComponents(year: day.year, month: day.month, day: day.day, hour: h, minute: min, second: s))
    }

    static func parseDuration(_ value: String) -> TimeInterval? {
        var total: TimeInterval = 0
        var number = ""
        var inTime = false
        for character in value {
            switch character {
            case "P", "+": continue
            case "-": return nil
            case "T": inTime = true
            case "0"..."9": number.append(character)
            default:
                guard let n = Double(number) else { return nil }
                number = ""
                switch (character, inTime) {
                case ("W", _): total += n * 604_800
                case ("D", _): total += n * 86_400
                case ("H", true): total += n * 3_600
                case ("M", true): total += n * 60
                case ("S", true): total += n
                default: return nil
                }
            }
        }
        return total
    }

    static func parseRule(_ value: String, zone: TimeZone) -> RecurrenceRule? {
        var fields: [String: String] = [:]
        for part in value.split(separator: ";") {
            let pair = part.split(separator: "=", maxSplits: 1).map(String.init)
            if pair.count == 2 { fields[pair[0].uppercased()] = pair[1] }
        }
        let frequency: RecurrenceRule.Frequency
        switch fields["FREQ"] {
        case "DAILY": frequency = .daily
        case "WEEKLY": frequency = .weekly
        case "MONTHLY": frequency = .monthly
        case "YEARLY": frequency = .yearly
        default: return nil
        }
        let map = ["SU": 1, "MO": 2, "TU": 3, "WE": 4, "TH": 5, "FR": 6, "SA": 7]
        let weekdays = Set((fields["BYDAY"] ?? "").split(separator: ",").compactMap { map[String($0.suffix(2))] })
        // "BYDAY=1TH" (first Thursday) or "-1FR" (last Friday) in a monthly rule.
        let ordinal = frequency == .monthly ? (fields["BYDAY"] ?? "").split(separator: ",").first.flatMap { Int($0.dropLast(2)) } : nil
        return RecurrenceRule(
            frequency: frequency,
            interval: Int(fields["INTERVAL"] ?? "1") ?? 1,
            weekdays: weekdays,
            until: fields["UNTIL"].flatMap { parseDateTime($0, zone: zone) },
            count: fields["COUNT"].flatMap(Int.init),
            weekdayOrdinal: ordinal
        )
    }
}
