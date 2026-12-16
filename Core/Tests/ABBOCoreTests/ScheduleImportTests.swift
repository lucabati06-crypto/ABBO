import Foundation
import Testing
@testable import ABBOCore

@MainActor
@Suite("Timetable from a picture")
struct ScheduleImportTests {
    let now = date(2026, 12, 16, 10, in: rome)
    let message = "queste sono le classi mie in america a new orleans, dal 18 gennaio fino al 8 di maggio; tra l'altro sempre in america avrò tennis dalle 6:00 di mattina alle 9 di mattina; registrale con il fuso di new orleans; fa lo stesso se con il calendario  di adesso che segue l'ora europea, le vedo in orario differente"

    @Test("Range, time zone and extra items come from the message")
    func lucaMessage() {
        let (engine, store, _) = makeEngine(now: now)
        let entries = [
            ScheduleGridEntry(title: "BA-B101-002", weekday: 3, start: .init(hour: 9, minute: 30), end: .init(hour: 10, minute: 45)),
            ScheduleGridEntry(title: "BA-B101-002", weekday: 5, start: .init(hour: 9, minute: 30), end: .init(hour: 10, minute: 45)),
            ScheduleGridEntry(title: "ACCT-B203-002", weekday: 2, start: .init(hour: 11, minute: 30), end: .init(hour: 12, minute: 20)),
            ScheduleGridEntry(title: "ACCT-B203-002", weekday: 4, start: .init(hour: 11, minute: 30), end: .init(hour: 12, minute: 20)),
            ScheduleGridEntry(title: "ACCT-B203-002", weekday: 6, start: .init(hour: 11, minute: 30), end: .init(hour: 12, minute: 20)),
        ]
        let result = ScheduleImport.build(entries: entries, message: message, now: now, defaultZone: rome,
                                          categories: store.categories(includeDeleted: false), engine: engine)
        #expect(result.zoneID == "America/Chicago")
        #expect(result.from == LocalDate(year: 2027, month: 1, day: 18))
        #expect(result.until == LocalDate(year: 2027, month: 5, day: 8))
        #expect(result.proposal.candidates.count == 2)
        let ba = result.proposal.candidates.first { $0.activity.title == "BA-B101-002" }!.activity
        #expect(ba.start == date(2027, 1, 19, 9, 30))   // first Tuesday, New Orleans time
        #expect(ba.recurrence?.weekdays == [3, 5])
        #expect(ba.timeZoneID == "America/Chicago")
        let acct = result.proposal.candidates.first { $0.activity.title == "ACCT-B203-002" }!.activity
        #expect(acct.start == date(2027, 1, 18, 11, 30))
        #expect(result.needsDays.count == 1)
        #expect(result.needsDays.first?.title == "Tennis")
        #expect(result.needsDays.first?.time == .init(hour: 6, minute: 0))
        #expect(result.needsDays.first?.endTime == .init(hour: 9, minute: 0))

        // Committing the preview saves real weekly series.
        _ = ImportPlanner.commit(result.proposal, engine: engine, allowOverlaps: false)
        let window = DateInterval(start: date(2027, 1, 18), end: date(2027, 1, 25))
        #expect(engine.occurrences(in: window).count == 5)
        let after = engine.occurrences(in: DateInterval(start: date(2027, 5, 9), end: date(2027, 5, 20)))
        #expect(after.isEmpty)
    }

    @Test("Follow-up with days creates a weekly series in the named zone")
    func tennisFollowUp() {
        let (engine, store, _) = makeEngine(now: now)
        let assistant = LocalAssistant(engine: engine, now: { now })
        let command = RuleBasedParser.parse("Tennis lunedì e mercoledì dalle 6 alle 9 di mattina dal 18 gennaio all'8 maggio con il fuso di New Orleans",
                                            now: now, timeZone: rome, categories: store.categories(includeDeleted: false), fallbackLanguage: "it")
        #expect(command.weekdays == [2, 4])
        #expect(command.timeZoneID == "America/Chicago")
        #expect(command.title == "Tennis")
        let reply = assistant.handle(command, messageID: UUID())
        #expect(!reply.batchIDs.isEmpty)
        let tennis = store.activities(includeDeleted: false).first!
        #expect(tennis.start == date(2027, 1, 18, 6))
        #expect(tennis.end == date(2027, 1, 18, 9))
        #expect(tennis.recurrence?.until != nil)
    }

    @Test("OCR junk is cleaned and times snap like the real timetable")
    func tidyReading() {
        let raw = [
            RawGridBlock(title: "ACCT-B203-002źłź", weekday: 2, startMinutes: 695, endMinutes: 745),
            RawGridBlock(title: "ACCT-B203-002", weekday: 4, startMinutes: 695, endMinutes: 745),
            RawGridBlock(title: "ACCT-2202-002", weekday: 6, startMinutes: 695, endMinutes: 745),
            RawGridBlock(title: "BA-B101-002", weekday: 3, startMinutes: 575, endMinutes: 650),
            RawGridBlock(title: "MGT-B300-05łł", weekday: 3, startMinutes: 1020, endMinutes: 1095),
        ]
        let tidy = ScheduleImport.tidy(raw)
        #expect(tidy.filter { $0.title == "ACCT-B203-002" }.count == 3)
        #expect(tidy[0].start == .init(hour: 11, minute: 30) && tidy[0].end == .init(hour: 12, minute: 20))
        #expect(tidy[3].start == .init(hour: 9, minute: 30) && tidy[3].end == .init(hour: 10, minute: 45))
        #expect(tidy[4].title == "MGT-B300-05")
    }
}
