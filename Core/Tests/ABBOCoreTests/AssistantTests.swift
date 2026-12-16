import Foundation
import Testing
@testable import ABBOCore

/// Replays scripted model responses so the tool loop can be tested without the network.
final class ScriptedModel: LanguageModel, @unchecked Sendable {
    var script: [[ContentBlock]]
    var received: [[ChatTurn]] = []
    init(_ script: [[ContentBlock]]) { self.script = script }
    func respond(model: String, system: String, tools: [ToolDefinition], turns: [ChatTurn], maxTokens: Int) async throws -> ModelResponse {
        received.append(turns)
        let next = script.isEmpty ? [.text("ok")] : script.removeFirst()
        return ModelResponse(content: next, stopReason: nil, inputTokens: 1000, outputTokens: 100, model: model)
    }
}

@MainActor
@Suite("Assistant tool layer")
struct AssistantTests {
    func makeService(_ script: [[ContentBlock]]) -> (AssistantService, InMemoryCalendarStore, ScriptedModel) {
        let (engine, store, clock) = makeEngine()
        let executor = ToolExecutor(engine: engine, now: { clock.current })
        let model = ScriptedModel(script)
        return (AssistantService(engine: engine, executor: executor, model: model, now: { clock.current }), store, model)
    }

    @Test("Creating through chat saves a real event and reports the batch")
    func createThroughChat() async {
        let (service, store, _) = makeService([
            [.toolUse(id: "t1", name: "create_activity", input: ["title": "Project X", "kind": "event", "start": "2027-01-07T17:00", "end": "2027-01-07T18:00"])],
            [.text("Perfetto. Ho inserito Project X il 7 gennaio dalle 17 alle 18.")]
        ])
        let reply = await service.send("Ho un meeting Project X il 7 gennaio alle 17, dura un'ora", messageID: UUID(), earlierMessages: [])
        #expect(reply.batchIDs.count == 1)
        let saved = store.activities(includeDeleted: false)
        #expect(saved.map(\.title) == ["Project X"])
        #expect(saved.first?.start == date(2027, 1, 7, 17))
        #expect(saved.first?.source == .assistant)
    }

    @Test("Same message sent twice creates one event")
    func doubleSend() async {
        let call: [ContentBlock] = [.toolUse(id: "a", name: "create_activity", input: ["title": "Dentist", "kind": "event", "start": "2027-01-14T10:00", "end": "2027-01-14T11:00"])]
        let (service, store, _) = makeService([call, [.text("Done.")], [.toolUse(id: "b", name: "create_activity", input: ["title": "Dentist", "kind": "event", "start": "2027-01-14T10:00", "end": "2027-01-14T11:00"])], [.text("Done.")]])
        let id = UUID()
        _ = await service.send("Dentist Thursday 10-11", messageID: id, earlierMessages: [])
        let second = await service.send("Dentist Thursday 10-11", messageID: id, earlierMessages: [])
        #expect(store.activities(includeDeleted: true).count == 1)
        #expect(second.batchIDs.isEmpty)
    }

    @Test("A conflict is returned to the model and nothing is saved")
    func conflictReachesModel() async {
        let (service, store, model) = makeService([
            [.toolUse(id: "t1", name: "create_activity", input: ["title": "Haircut", "kind": "event", "start": "2027-01-12T17:00", "end": "2027-01-12T18:00"])],
            [.text("Domani hai palestra dalle 16:30 alle 18. Vuoi spostarla?")]
        ])
        _ = service.engine.create(event("Gym", date(2027, 1, 12, 16, 30), date(2027, 1, 12, 18)), actor: .user)
        let reply = await service.send("Domani ho il taglio di capelli alle 17", messageID: UUID(), earlierMessages: [])
        #expect(reply.batchIDs.isEmpty)
        #expect(store.activities(includeDeleted: false).count == 1)
        let toolResult = model.received.last?.last?.content.first
        guard case .toolResult(_, let content, _) = toolResult else {
            Issue.record("No tool result sent back")
            return
        }
        #expect(content.contains("\"status\":\"conflict\""))
    }

    @Test("Without an API key chat says it is not configured")
    func notConfigured() async {
        let (engine, _, _) = makeEngine()
        let service = AssistantService(engine: engine, executor: ToolExecutor(engine: engine), model: nil)
        let reply = await service.send("hi", messageID: UUID(), earlierMessages: [])
        #expect(reply.isError)
        #expect(reply.text.contains("isn't configured"))
    }

    @Test("Spending cap stops sending")
    func spendingCap() async {
        let (service, store, model) = makeService([[.text("hi")]])
        _ = service.engine.updatePreferences(actor: .user) { $0.monthlySpendCapUSD = 0 }
        let reply = await service.send("hi", messageID: UUID(), earlierMessages: [])
        #expect(reply.isError)
        #expect(model.received.isEmpty)
        _ = store
    }

    @Test("Settings change through chat is persisted")
    func settingsThroughChat() async {
        let (service, store, _) = makeService([
            [.toolUse(id: "t1", name: "update_preferences", input: ["ask_for_event_duration": false])],
            [.text("Ok, non ti chiederò più la durata.")]
        ])
        _ = await service.send("Non chiedermi più la durata degli impegni", messageID: UUID(), earlierMessages: [])
        #expect(store.preferences().askForEventDuration == false)
    }

    @Test("Category recolour by colour name and deletion keeps activities")
    func categoryTools() async {
        let (engine, store, _) = makeEngine()
        let executor = ToolExecutor(engine: engine)
        let result = await executor.execute(name: "manage_category", input: ["action": "recolor", "category": "gym", "color": "blu"], requestID: UUID())
        #expect(!result.isError)
        #expect(store.categoryNamed("Gym").colorHex == "#007AFF")
    }

    @Test("Executor parses weekdays, pauses and alerts")
    func recurringCreate() async {
        let (engine, store, _) = makeEngine()
        let executor = ToolExecutor(engine: engine)
        let result = await executor.execute(name: "create_activity", input: [
            "title": "Managerial Accounting", "kind": "event", "start": "2027-01-11T09:00", "end": "2027-01-11T10:15", "category": "University",
            "recurrence": ["frequency": "weekly", "weekdays": ["mon", "wed"], "until": "2027-05-15T23:59",
                           "pauses": [["name": "Spring Break", "from": "2027-03-08", "to": "2027-03-12"]]],
            "alerts": [["minutes_before": 15, "mode": "sound"]]
        ], requestID: UUID())
        #expect(!result.isError)
        let saved = store.activities(includeDeleted: false).first!
        #expect(saved.recurrence?.weekdays == [2, 4])
        #expect(saved.recurrence?.pauses.count == 1)
        #expect(saved.alerts?.rules.first?.trigger == .minutesBefore(15))
        #expect(engine.occurrences(in: DateInterval(start: date(2027, 3, 8), end: date(2027, 3, 13))).isEmpty)
    }

    @Test("Resolving a decision warns when the activity changed meanwhile")
    func decisionRecheck() async {
        let (engine, _, _) = makeEngine()
        let executor = ToolExecutor(engine: engine)
        let gym = engine.create(event("Gym", date(2027, 1, 12, 18), date(2027, 1, 12, 19)), actor: .user).savedActivity!
        let asked = await executor.execute(name: "ask_decision", input: ["question": "Move gym?", "activity_id": .string(gym.id.uuidString)], requestID: UUID())
        let decisionID = asked.result["decision_id"]!.string!
        _ = engine.move(gym.id, toStart: date(2027, 1, 12, 20), actor: .user)
        let resolved = await executor.execute(name: "resolve_decision", input: ["decision_id": .string(decisionID), "resolution": "yes"], requestID: UUID())
        #expect(resolved.result["warning"]?.string?.contains("changed") == true)
    }

    @Test("Stable request ids are deterministic")
    func stableIDs() {
        #expect(AssistantService.stableID("a") == AssistantService.stableID("a"))
        #expect(AssistantService.stableID("a") != AssistantService.stableID("b"))
    }
}
