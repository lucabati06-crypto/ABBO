import Foundation
import Testing
@testable import ABBOCore

@MainActor
@Suite("Free chat without AI")
struct LocalAssistantTests {
    // Monday 11 January 2027, 08:00 in New Orleans.
    let now = date(2027, 1, 11, 8)

    func parse(_ text: String, categories: [ActivityCategory] = ActivityCategory.defaults()) -> LocalCommand {
        RuleBasedParser.parse(text, now: now, timeZone: newOrleans, categories: categories, fallbackLanguage: "it")
    }

    @Test("Italian event with day, time and duration")
    func italianEvent() {
        let c = parse("Palestra domani alle 18 per un'ora")
        #expect(c.action == .create)
        #expect(c.language == "it")
        #expect(c.date == LocalDate(year: 2027, month: 1, day: 12))
        #expect(c.time == .init(hour: 18, minute: 0))
        #expect(c.durationMinutes == 60)
        #expect(c.categoryName == "Gym")
        #expect(c.title == "Palestra")
    }

    @Test("Reminder with weekday and title after 'di'")
    func reminder() {
        let c = parse("Ricordami di chiamare mamma venerdì alle 10:30")
        #expect(c.action == .create)
        #expect(c.kind == .reminder)
        #expect(c.title == "Chiamare mamma")
        #expect(c.date == LocalDate(year: 2027, month: 1, day: 15))
        #expect(c.time == .init(hour: 10, minute: 30))
    }

    @Test("English range and pm times")
    func englishRange() {
        let c = parse("Add dentist appointment on Thursday from 3pm to 4:30pm")
        #expect(c.action == .create)
        #expect(c.language == "en")
        #expect(c.date == LocalDate(year: 2027, month: 1, day: 14))
        #expect(c.time == .init(hour: 15, minute: 0))
        #expect(c.endTime == .init(hour: 16, minute: 30))
        #expect(c.title.lowercased().contains("dentist"))
    }

    @Test("Deadline with month name")
    func deadline() {
        let c = parse("Scadenza tesina entro il 20 gennaio")
        #expect(c.kind == .deadline)
        #expect(c.date == LocalDate(year: 2027, month: 1, day: 20))
        #expect(c.title == "Tesina")
    }

    @Test("Move, delete, complete, list and undo intents")
    func intents() {
        let move = parse("Sposta la palestra alle 19")
        #expect(move.action == .move)
        #expect(move.target == "palestra")
        #expect(move.newTime == .init(hour: 19, minute: 0))
        #expect(parse("Cancella il dentista di giovedì").action == .delete)
        #expect(parse("annulla").action == .undo)
        #expect(parse("Cosa ho domani?").action == .list)
        #expect(parse("Ho finito la tesina").action == .complete)
        #expect(parse("sì").action == .confirm)
    }

    @Test("Created event is really saved, with an operation batch")
    func createsEvent() {
        let (engine, store, _) = makeEngine(now: now)
        let assistant = LocalAssistant(engine: engine, now: { now })
        let reply = assistant.handle(parse("Palestra domani alle 18 per un'ora", categories: store.categories(includeDeleted: false)), messageID: UUID())
        #expect(!reply.batchIDs.isEmpty)
        let saved = store.activities(includeDeleted: false).first { $0.title == "Palestra" }
        #expect(saved?.start == date(2027, 1, 12, 18))
        #expect(saved?.end == date(2027, 1, 12, 19))
        #expect(saved?.categoryID == store.categoryNamed("Gym").id)
    }

    @Test("Asks for the time, then completes the request")
    func asksForTime() {
        let (engine, store, _) = makeEngine(now: now)
        let assistant = LocalAssistant(engine: engine, now: { now })
        let first = assistant.handle(parse("Aggiungi cena con Marco venerdì"), messageID: UUID())
        #expect(first.batchIDs.isEmpty)
        #expect(store.activities(includeDeleted: false).isEmpty)
        let second = assistant.handle(parse("alle 20"), messageID: UUID())
        #expect(!second.batchIDs.isEmpty)
        #expect(store.activities(includeDeleted: false).first?.start == date(2027, 1, 15, 20))
    }

    @Test("Overlap asks first and saves only after yes")
    func overlap() {
        let (engine, store, _) = makeEngine(now: now)
        _ = engine.create(event("Lezione", date(2027, 1, 12, 18), date(2027, 1, 12, 20)), actor: .user)
        let assistant = LocalAssistant(engine: engine, now: { now })
        let ask = assistant.handle(parse("Palestra domani alle 18 per un'ora"), messageID: UUID())
        #expect(ask.batchIDs.isEmpty)
        #expect(store.activities(includeDeleted: false).count == 1)
        let yes = assistant.handle(parse("sì"), messageID: UUID())
        #expect(!yes.batchIDs.isEmpty)
        #expect(store.activities(includeDeleted: false).count == 2)
    }

    @Test("Move keeps duration; undo restores")
    func moveAndUndo() {
        let (engine, store, _) = makeEngine(now: now)
        _ = engine.create(event("Palestra", date(2027, 1, 12, 18), date(2027, 1, 12, 19), category: store.categoryNamed("Gym").id), actor: .user)
        let assistant = LocalAssistant(engine: engine, now: { now })
        let moved = assistant.handle(parse("Sposta la palestra alle 20"), messageID: UUID())
        #expect(!moved.batchIDs.isEmpty)
        let item = store.activities(includeDeleted: false).first!
        #expect(item.start == date(2027, 1, 12, 20))
        #expect(item.end == date(2027, 1, 12, 21))
        _ = assistant.handle(parse("annulla"), messageID: UUID())
        #expect(store.activities(includeDeleted: false).first?.start == date(2027, 1, 12, 18))
    }

    @Test("Unknown text changes nothing and explains")
    func unknown() {
        let (engine, store, _) = makeEngine(now: now)
        let assistant = LocalAssistant(engine: engine, now: { now })
        let reply = assistant.handle(parse("ciao come stai"), messageID: UUID())
        #expect(reply.batchIDs.isEmpty)
        #expect(store.activities(includeDeleted: false).isEmpty)
        #expect(reply.text.contains("Palestra"))
    }

    @Test("More phrasings")
    func morePhrasings() {
        let alarm = parse("Sveglia domani alle 6")
        #expect(alarm.kind == .alarm && alarm.time == .init(hour: 6, minute: 0))
        let lesson = parse("Lezione lunedì prossimo dalle 9 alle 11")
        #expect(lesson.date == LocalDate(year: 2027, month: 1, day: 18))
        #expect(lesson.time == .init(hour: 9, minute: 0) && lesson.endTime == .init(hour: 11, minute: 0))
        #expect(lesson.categoryName == "University")
        let task = parse("Devo comprare il latte")
        #expect(task.action == .create && task.kind == .task && task.title == "Comprare il latte")
        let dentist = parse("Dentista il 15/1 alle 14:30")
        #expect(dentist.date == LocalDate(year: 2027, month: 1, day: 15) && dentist.time == .init(hour: 14, minute: 30))
        let two = parse("Studio giovedì alle 15 per 2 ore")
        #expect(two.durationMinutes == 120 && two.title == "Studio")
    }
}
