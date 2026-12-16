import Foundation
import Testing
@testable import ABBOCore

@MainActor
@Suite("Repeats beyond every week")
struct RepeatRhythmTests {
    let rome = TimeZone(identifier: "Europe/Rome")!
    let now = date(2026, 12, 16, 21)

    func run(_ messages: [String]) -> (InMemoryCalendarStore, [String]) {
        let (engine, store, _) = makeEngine(now: now)
        engine.updatePreferences(actor: .user) { $0.timeZoneID = "Europe/Rome" }
        let assistant = LocalAssistant(engine: engine, now: { self.now })
        var replies: [String] = []
        for text in messages {
            let parts = RuleBasedParser.parseAll(text, now: now, timeZone: rome, categories: ActivityCategory.defaults(), fallbackLanguage: "it")
            replies.append(assistant.handleAll(parts, messageID: UUID()).text)
        }
        return (store, replies)
    }

    func series(_ store: InMemoryCalendarStore, _ title: String) -> [Activity] {
        store.activities(includeDeleted: false).filter { $0.title == title }
    }

    @Test("Saying the days again changes the existing series instead of adding one")
    func tennisAllWeekdays() {
        let (store, replies) = run([
            "Tennis lunedì e venerdì dalle 6 alle 9 di mattina dal 18 gennaio all'8 maggio con il fuso di New Orleans",
            "ho anche tennis ogni giorno da lunedi a venerdi, dalle 6 di mattina alle 9 di mattina, dall'18 di gennaio al 8 di maggio 2027, con il fuso di new orleans",
        ])
        let tennis = series(store, "Tennis")
        #expect(tennis.count == 1, "\(replies)")
        #expect(tennis.first?.recurrence?.weekdays == [2, 3, 4, 5, 6])
        #expect(tennis.first?.timeZoneID == "America/Chicago")
        #expect(replies.last?.contains("aggiornato") == true)
        let window = DateInterval(start: date(2027, 1, 18, 0, in: TimeZone(identifier: "America/Chicago")!),
                                  end: date(2027, 1, 23, 0, in: TimeZone(identifier: "America/Chicago")!))
        let occurrences = RecurrenceExpander.occurrences(of: tennis[0], in: window, currentTimeZone: rome)
        #expect(occurrences.count == 5)
    }

    @Test("Every two weeks, every few days, and monthly")
    func rhythms() {
        let (store, replies) = run([
            "Volontariato ogni secondo sabato alle 9",
            "Pulizie ogni due settimane il martedì alle 18",
            "Annaffiare le piante ogni 3 giorni alle 8",
            "Club del libro il primo giovedì del mese alle 21",
            "Affitto il 5 di ogni mese alle 10",
        ])
        let volunteer = series(store, "Volontariato").first?.recurrence
        #expect(volunteer?.frequency == .weekly && volunteer?.interval == 2 && volunteer?.weekdays == [7], "\(replies)")
        let cleaning = series(store, "Pulizie").first?.recurrence
        #expect(cleaning?.interval == 2 && cleaning?.weekdays == [3])
        let plants = store.activities(includeDeleted: false).first { $0.title.lowercased().contains("piante") }
        #expect(plants?.recurrence?.frequency == .daily && plants?.recurrence?.interval == 3)
        let club = store.activities(includeDeleted: false).first { $0.title.lowercased().contains("club") }
        #expect(club?.recurrence?.frequency == .monthly && club?.recurrence?.weekdayOrdinal == 1 && club?.recurrence?.weekdays == [5])
        #expect(club?.title == "Club del libro")
        // First Thursday of January 2027 is the 7th.
        #expect(club?.start == date(2027, 1, 7, 21, in: rome))
        let rent = series(store, "Affitto").first
        #expect(rent?.recurrence?.frequency == .monthly && rent?.recurrence?.weekdayOrdinal == nil)
        #expect(rent?.start == date(2027, 1, 5, 10, in: rome))
    }
}
