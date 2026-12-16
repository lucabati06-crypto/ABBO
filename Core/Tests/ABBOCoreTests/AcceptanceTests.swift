import Foundation
import Testing
@testable import ABBOCore

/// Engine-level versions of the acceptance scenarios in spec §72.
/// Scenarios that need the AI, the OS or the network are covered in later versions.
@MainActor
@Suite("Spec §72 acceptance scenarios (engine level)")
struct AcceptanceTests {

    @Test("Creation is really saved and readable back")
    func creationIsSaved() {
        let (engine, store, _) = makeEngine()
        let outcome = engine.create(event("Project X", date(2027, 1, 7, 17), date(2027, 1, 7, 18)), actor: .assistant)
        let saved = try! #require(outcome.savedActivity)
        #expect(outcome.isCompleted)
        #expect(store.activity(id: saved.id) == saved)
        #expect(store.history().last?.action == .created)
    }

    @Test("Move keeps identity, title, category, duration, notes and alerts")
    func moveKeepsOriginalData() {
        let (engine, store, _) = makeEngine()
        let gym = store.categoryNamed("Gym")
        var original = event("Gym", date(2027, 1, 12, 18), date(2027, 1, 12, 19), category: gym.id)
        original.notes = "Leg day"
        original.alerts = AlertOverride(rules: [AlertRule(trigger: .minutesBefore(15), mode: .vibration)])
        let created = engine.create(original, actor: .user).savedActivity!

        let moved = engine.move(created.id, toStart: date(2027, 1, 12, 19), actor: .assistant).savedActivity!

        #expect(moved.id == created.id)
        #expect(moved.title == "Gym")
        #expect(moved.categoryID == gym.id)
        #expect(moved.notes == "Leg day")
        #expect(moved.alerts == created.alerts)
        #expect(moved.duration == 3600)
        #expect(moved.end == date(2027, 1, 12, 20))
        #expect(store.activities(includeDeleted: true).count == 1)
        #expect(store.history().last?.action == .moved)
    }

    @Test("Overlap returns a conflict and changes nothing")
    func overlapChangesNothing() {
        let (engine, store, _) = makeEngine()
        let gym = engine.create(event("Gym", date(2027, 1, 12, 16, 30), date(2027, 1, 12, 18)), actor: .user).savedActivity!

        let outcome = engine.create(event("Haircut", date(2027, 1, 12, 17), date(2027, 1, 12, 18)), actor: .assistant)

        #expect(outcome.conflictList.map(\.existing.activity.id) == [gym.id])
        #expect(store.activities(includeDeleted: false).count == 1)
        #expect(store.activity(id: gym.id) == gym)
    }

    @Test("Conflicting changes checked together: add haircut and move gym in one batch")
    func batchCheckedJointly() {
        let (engine, store, _) = makeEngine()
        let gym = engine.create(event("Gym", date(2027, 1, 12, 16, 30), date(2027, 1, 12, 18)), actor: .user).savedActivity!
        var movedGym = gym
        movedGym.start = date(2027, 1, 12, 19)
        movedGym.end = date(2027, 1, 12, 20)

        let outcome = engine.applyBatch([
            .create(event("Haircut", date(2027, 1, 12, 17), date(2027, 1, 12, 18))),
            .update(gym.id, movedGym)
        ], actor: .assistant)

        #expect(outcome.isCompleted)
        #expect(store.activity(id: gym.id)?.start == date(2027, 1, 12, 19))
        #expect(store.activities(includeDeleted: false).count == 2)
        // One batch, so one undo reverts both.
        let batch = outcome.receipt!.batchID
        #expect(engine.undo(batchID: batch, actor: .user).isCompleted)
        #expect(store.activities(includeDeleted: false).count == 1)
        #expect(store.activity(id: gym.id)?.start == date(2027, 1, 12, 16, 30))
    }

    @Test("Activity hidden by a category filter is still detected as a conflict")
    func hiddenCategoryStillConflicts() {
        let (engine, store, _) = makeEngine()
        let training = store.categoryNamed("Training")
        _ = engine.create(event("Tennis", date(2027, 1, 13, 9), date(2027, 1, 13, 11), category: training.id), actor: .user)
        // The engine has no notion of filters; views filter afterwards. A conflict is always found.
        let outcome = engine.create(event("Study", date(2027, 1, 13, 10), date(2027, 1, 13, 12)), actor: .user)
        #expect(outcome.conflictList.count == 1)
    }

    @Test("Cancelling one occurrence leaves the series intact")
    func cancelSingleOccurrence() {
        let (engine, store, _) = makeEngine()
        var course = event("Managerial Accounting", date(2027, 1, 11, 9), date(2027, 1, 11, 10, 15))
        course.recurrence = RecurrenceRule(frequency: .weekly, weekdays: [2, 4], until: date(2027, 5, 15, 23, 59))
        let series = engine.create(course, actor: .user).savedActivity!
        let window = DateInterval(start: date(2027, 1, 11), end: date(2027, 1, 18))
        #expect(engine.occurrences(in: window).count == 2)

        let wednesday = date(2027, 1, 13, 9)
        #expect(engine.cancelOccurrence(seriesID: series.id, originalStart: wednesday, actor: .user).isCompleted)

        let after = engine.occurrences(in: window)
        #expect(after.count == 1)
        #expect(after.first?.start == date(2027, 1, 11, 9))
        #expect(store.activity(id: series.id)?.recurrence == course.recurrence)
        #expect(engine.occurrences(in: DateInterval(start: date(2027, 1, 18), end: date(2027, 1, 25))).count == 2)
    }

    @Test("Cancellation already done by the user is not repeated when Canvas reports it (spec §45)")
    func alreadyCancelledIsRecognised() {
        let (engine, _, clock) = makeEngine(now: date(2027, 1, 12, 14))
        var course = event("Managerial Accounting", date(2027, 1, 11, 9), date(2027, 1, 11, 10, 15))
        course.recurrence = RecurrenceRule(frequency: .weekly, weekdays: [2, 4])
        let series = engine.create(course, actor: .user).savedActivity!
        let wednesday = date(2027, 1, 13, 9)

        let byUser = engine.cancelOccurrence(seriesID: series.id, originalStart: wednesday, actor: .assistant)
        #expect(byUser.isCompleted)

        clock.advance(minutes: 30)
        let byCanvas = engine.cancelOccurrence(seriesID: series.id, originalStart: wednesday, actor: .canvas)
        guard case .noChangeNeeded(_, let entry) = byCanvas else {
            Issue.record("Expected noChangeNeeded, got \(byCanvas)")
            return
        }
        #expect(entry?.timestamp == date(2027, 1, 12, 14))
        #expect(entry?.actor == .assistant)
    }

    @Test("Untimed task is listed as untimed, not on the grid")
    func untimedTask() {
        let (engine, _, _) = makeEngine()
        let task = Activity(title: "Read chapter 4", kind: .task, day: LocalDate(year: 2027, month: 1, day: 11), timeZoneID: newOrleans.identifier)
        #expect(engine.create(task, actor: .user).isCompleted)
        let occurrences = engine.occurrences(in: DateInterval(start: date(2027, 1, 11), end: date(2027, 1, 12)))
        #expect(occurrences.count == 1)
        #expect(occurrences.first?.start == nil)
        #expect(occurrences.first?.busyInterval == nil)
    }

    @Test("Overdue task keeps its original date and is classified correctly")
    func overdueKeepsDate() {
        let (engine, store, clock) = makeEngine(now: date(2027, 1, 11, 8))
        let planned = Activity(title: "Essay outline", kind: .task, day: LocalDate(year: 2027, month: 1, day: 11),
                               dueDate: date(2027, 1, 20, 23, 59), timeZoneID: newOrleans.identifier)
        let deadline = Activity(title: "Lab report", kind: .deadline, dueDate: date(2027, 1, 12, 23, 59), timeZoneID: newOrleans.identifier)
        let pastEvent = event("Lecture", date(2027, 1, 11, 9), date(2027, 1, 11, 10))
        let a = engine.create(planned, actor: .user).savedActivity!
        let b = engine.create(deadline, actor: .user).savedActivity!
        _ = engine.create(pastEvent, actor: .user)

        clock.current = date(2027, 1, 13, 9)
        let overdue = engine.overdueTasks()
        #expect(overdue.count == 2)
        #expect(overdue.first { $0.activity.id == a.id }?.reason == .notDoneOnPlannedDay)
        #expect(overdue.first { $0.activity.id == b.id }?.reason == .pastDeadline)
        #expect(store.activity(id: a.id)?.day == LocalDate(year: 2027, month: 1, day: 11))
    }

    @Test("Preference change is really stored")
    func preferenceChange() {
        let (engine, store, _) = makeEngine()
        let result = engine.updatePreferences(actor: .assistant) { $0.askForEventDuration = false }
        #expect((try? result.get())?.askForEventDuration == false)
        #expect(store.preferences().askForEventDuration == false)
        #expect(store.history().last?.action == .preferencesChanged)
    }

    @Test("Undo restores the previous state")
    func undoRestores() {
        let (engine, store, _) = makeEngine()
        let gym = engine.create(event("Gym", date(2027, 1, 12, 18), date(2027, 1, 12, 19)), actor: .user).savedActivity!
        let move = engine.move(gym.id, toStart: date(2027, 1, 12, 19), actor: .assistant)
        #expect(engine.undo(batchID: move.receipt!.batchID, actor: .user).isCompleted)
        let restored = store.activity(id: gym.id)!
        #expect(restored.start == date(2027, 1, 12, 18))
        #expect(restored.end == date(2027, 1, 12, 19))
        #expect(store.history().first { $0.batchID == move.receipt!.batchID }?.undoneBy != nil)
        // Undoing twice does nothing.
        if case .noChangeNeeded = engine.undo(batchID: move.receipt!.batchID, actor: .user) {} else {
            Issue.record("Second undo should be a no-op")
        }
    }

    @Test("Undo refuses to overwrite a later change")
    func undoDetectsLaterChange() {
        let (engine, store, _) = makeEngine()
        let gym = engine.create(event("Gym", date(2027, 1, 12, 18), date(2027, 1, 12, 19)), actor: .user).savedActivity!
        let move = engine.move(gym.id, toStart: date(2027, 1, 12, 19), actor: .assistant)
        _ = engine.update(gym.id, actor: .user) { $0.title = "Gym (legs)" }

        let outcome = engine.undo(batchID: move.receipt!.batchID, actor: .user)
        guard case .stale(let current) = outcome else {
            Issue.record("Expected stale, got \(outcome)")
            return
        }
        #expect(current.title == "Gym (legs)")
        #expect(store.activity(id: gym.id)?.start == date(2027, 1, 12, 19))
    }

    @Test("Time zone: a fixed New Orleans class stays at New Orleans time when the user is in Italy")
    func fixedZoneSurvivesTravel() {
        let (engine, _, _) = makeEngine()
        let lecture = event("Lecture", date(2027, 1, 11, 9), date(2027, 1, 11, 10))
        _ = engine.create(lecture, actor: .user)
        _ = engine.updatePreferences(actor: .system) { $0.timeZoneID = rome.identifier }
        let occurrence = engine.occurrences(in: DateInterval(start: date(2027, 1, 11), end: date(2027, 1, 12))).first!
        #expect(occurrence.start == date(2027, 1, 11, 9, in: newOrleans))
        #expect(occurrence.start == date(2027, 1, 11, 16, in: rome))
    }

    @Test("Time zone: a floating wake-up keeps its local wall-clock time")
    func floatingFollowsUser() {
        let (engine, _, _) = makeEngine()
        var alarm = Activity(title: "Wake up", kind: .alarm, start: date(2027, 1, 11, 7), timeZoneID: newOrleans.identifier, anchor: .floating)
        alarm.recurrence = RecurrenceRule(frequency: .daily)
        _ = engine.create(alarm, actor: .user)
        _ = engine.updatePreferences(actor: .system) { $0.timeZoneID = rome.identifier }
        let occurrence = engine.occurrences(in: DateInterval(start: date(2027, 1, 20, 0, in: rome), end: date(2027, 1, 21, 0, in: rome))).first!
        #expect(occurrence.start == date(2027, 1, 20, 7, in: rome))
    }

    @Test("Save failure is reported honestly and nothing is stored")
    func saveFailureIsTransparent() {
        let (engine, store, _) = makeEngine()
        store.failNextWrite = true
        let outcome = engine.create(event("Dentist", date(2027, 1, 14, 10), date(2027, 1, 14, 11)), actor: .assistant)
        guard case .failed = outcome else {
            Issue.record("Expected failed, got \(outcome)")
            return
        }
        #expect(store.activities(includeDeleted: true).isEmpty)
    }

    @Test("After a move the old alert is replaced, not duplicated")
    func alertsFollowMove() {
        let (engine, _, _) = makeEngine(now: date(2027, 1, 12, 8))
        let gym = engine.create(event("Gym", date(2027, 1, 12, 18), date(2027, 1, 12, 19)), actor: .user).savedActivity!
        let before = engine.plannedAlerts()
        #expect(before.map(\.fireDate) == [date(2027, 1, 12, 17, 55)])

        _ = engine.move(gym.id, toStart: date(2027, 1, 12, 19), actor: .assistant)
        let after = engine.plannedAlerts()
        #expect(after.map(\.fireDate) == [date(2027, 1, 12, 18, 55)])
        #expect(after.count == 1)
    }

    @Test("Sending the same request twice creates one event")
    func duplicateRequest() {
        let (engine, store, _) = makeEngine()
        let request = UUID()
        let first = engine.create(event("Project X", date(2027, 1, 7, 17), date(2027, 1, 7, 18)), actor: .assistant, requestID: request)
        let second = engine.create(event("Project X", date(2027, 1, 7, 17), date(2027, 1, 7, 18)), actor: .assistant, requestID: request)
        #expect(first.isCompleted)
        guard case .alreadyApplied(let receipt) = second else {
            Issue.record("Expected alreadyApplied, got \(second)")
            return
        }
        #expect(receipt == first.receipt)
        #expect(store.activities(includeDeleted: true).count == 1)
    }
}
