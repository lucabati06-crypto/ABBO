import Foundation
import Testing
@testable import ABBOCore

@MainActor
@Suite("Luca's phrasings")
struct LucaPhrasingTests {
    let now = date(2026, 12, 16, 20, in: rome)

    func parse(_ text: String) -> LocalCommand {
        RuleBasedParser.parse(text, now: now, timeZone: rome, categories: ActivityCategory.defaults(), fallbackLanguage: "it")
    }

    @Test("Weekday ranges, morning ranges and New Orleans time", arguments: [
        "dal 18 di gennaio all'8 maggio, in ogni settimana, da lunedì a venerdì, ogni mattina ho allenamento tennis 6-9, fuso orario di New Orleans",
        "Dal 18 gennaio all'8 maggio ogni settimana da lunedì a venerdì ogni mattina allenamento tennis 6-9 fuso di New Orleans",
        "allenamento tennis dal lunedì al venerdì dalle 6 alle 9 di mattina dal 18 gennaio all'8 maggio con il fuso orario di new orleans",
        "Allenamento tennis lun-ven 6-9 dal 18/1 all'8/5, ora di New Orleans",
        "Tennis practice Monday to Friday 6am-9am from January 18 to May 8, New Orleans time",
    ])
    func weekdayRange(_ text: String) {
        let c = parse(text)
        #expect(c.action == .create)
        #expect(c.weekdays == [2, 3, 4, 5, 6])
        #expect(c.time == .init(hour: 6, minute: 0))
        #expect(c.endTime == .init(hour: 9, minute: 0))
        #expect(c.repeatFrom == LocalDate(year: 2027, month: 1, day: 18))
        #expect(c.repeatUntil == LocalDate(year: 2027, month: 5, day: 8))
        #expect(c.timeZoneID == "America/Chicago")
        #expect(c.title.lowercased().contains("tennis"))
    }

    @Test("Saved as Monday to Friday series in New Orleans time")
    func savesSeries() {
        let (engine, store, _) = makeEngine(now: now)
        let assistant = LocalAssistant(engine: engine, now: { now })
        let reply = assistant.handle(parse("dal 18 di gennaio all'8 maggio, in ogni settimana, da lunedì a venerdì, ogni mattina ho allenamento tennis 6-9, fuso orario di New Orleans"), messageID: UUID())
        #expect(!reply.batchIDs.isEmpty, "\(reply.text)")
        let window = DateInterval(start: date(2027, 1, 17), end: date(2027, 5, 10))
        let all = engine.occurrences(in: window)
        #expect(all.count == 80)   // 16 weeks x 5 days
        #expect(all.first?.start == date(2027, 1, 18, 6))
        #expect(all.last?.start == date(2027, 5, 7, 6))
        #expect(store.activities(includeDeleted: false).first?.timeZoneID == "America/Chicago")
    }

    @Test("Every day and weekends")
    func everyDay() {
        #expect(parse("Corsa ogni giorno alle 7").weekdays == [1, 2, 3, 4, 5, 6, 7])
        #expect(parse("Brunch nel weekend alle 11").weekdays == [1, 7])
        #expect(parse("Studio tutti i giorni feriali dalle 15 alle 17").weekdays == [2, 3, 4, 5, 6])
    }

    @Test("Things Luca actually wrote")
    func realMessages() {
        let tennis = parse("ho anche tennis ogni giorno da lunedi a venerdi, dalle 6 di mattina alle 9 di mattina, dall'18 di gennaio al 8 di maggio 2027, con il fuso di new orleans")
        #expect(tennis.title == "Tennis")
        #expect(tennis.weekdays == [2, 3, 4, 5, 6])
        #expect(tennis.time == .init(hour: 6, minute: 0) && tennis.endTime == .init(hour: 9, minute: 0))
        #expect(tennis.repeatUntil == LocalDate(year: 2027, month: 5, day: 8))

        let dinner = parse("Cena con lollo e fede domani di sera ricordamelo per tempo")
        #expect(dinner.title == "Cena con lollo e fede")
        #expect(dinner.time == .init(hour: 20, minute: 0))

        let typo = parse("ricodami domaniu alle 8 di mattina di scrivere alla professora di accounting")
        #expect(typo.action == .create && typo.kind == .reminder)
        #expect(typo.date == LocalDate(year: 2026, month: 12, day: 17))
        #expect(typo.time == .init(hour: 8, minute: 0))
        #expect(typo.title == "Scrivere alla professora di accounting")

        let move = parse("la cena di lollo e fede deve andare alle 8 alle 9 di sera ovvero alle 20 alle 21 di domani")
        #expect(move.action == .move)
        #expect(move.target.lowercased().contains("cena"))
        #expect(move.newTime == .init(hour: 20, minute: 0))
        #expect(move.endTime == .init(hour: 21, minute: 0))
        #expect(move.newDate == LocalDate(year: 2026, month: 12, day: 17))

        let email = parse("aggiungi di scrivere un email alla professora di accounting domani alle 8 di mattina")
        #expect(email.kind == .reminder)
        #expect(email.title == "Scrivere un email alla professora di accounting")
        #expect(email.time == .init(hour: 8, minute: 0))
    }
}
