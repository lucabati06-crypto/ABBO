import Foundation
import Testing
@testable import ABBOCore

@MainActor
@Test("Luca's long message doesn't crash")
func lucaLongMessage() {
    let text = "queste sono le classi mie in america a new orleans, dal 18 gennaio fino al 8 di maggio; tra l'altro sempre in america avrò tennis dalle 6:00 di mattina alle 9 di mattina; registrale con il fuso di new orleans; fa lo stesso se con il calendario  di adesso che segue l'ora europea, le vedo in orario differente"
    let c = RuleBasedParser.parse(text, now: date(2026, 12, 16, 10), timeZone: rome, categories: ActivityCategory.defaults(), fallbackLanguage: "it")
    let (engine, _, _) = makeEngine(now: date(2026, 12, 16, 10))
    let reply = LocalAssistant(engine: engine, now: { date(2026, 12, 16, 10) }).handle(c, messageID: UUID())
    #expect(c.action == .tooComplex)
    #expect(reply.batchIDs.isEmpty)
}
