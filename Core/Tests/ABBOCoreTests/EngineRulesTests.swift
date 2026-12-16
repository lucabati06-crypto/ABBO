import Foundation
import Testing
@testable import ABBOCore

@MainActor
@Suite("Calendar Engine rules")
struct EngineRulesTests {

    @Test("Event without an end keeps no invented duration")
    func noInventedDuration() {
        let (engine, _, _) = makeEngine()
        let saved = engine.create(event("Call with Marco", date(2027, 1, 12, 15), nil), actor: .assistant).savedActivity!
        #expect(saved.end == nil)
        #expect(saved.duration == nil)
        let moved = engine.move(saved.id, toStart: date(2027, 1, 12, 16), actor: .user).savedActivity!
        #expect(moved.end == nil)
    }

    @Test("Validation rejects bad input without saving")
    func validation() {
        let (engine, store, _) = makeEngine()
        #expect(engine.create(event("  ", date(2027, 1, 12, 9), nil), actor: .user) == .invalid(.emptyTitle))
        #expect(engine.create(event("X", date(2027, 1, 12, 9), date(2027, 1, 12, 8)), actor: .user) == .invalid(.endBeforeStart))
        #expect(engine.create(Activity(title: "No time", kind: .event), actor: .user) == .invalid(.missingStart))
        let ghost = UUID()
        #expect(engine.create(event("X", date(2027, 1, 12, 9), nil, category: ghost), actor: .user) == .invalid(.unknownCategory(ghost)))
        #expect(store.activities(includeDeleted: true).isEmpty)
    }

    @Test("Back-to-back events do not conflict")
    func backToBack() {
        let (engine, _, _) = makeEngine()
        _ = engine.create(event("A", date(2027, 1, 12, 9), date(2027, 1, 12, 10)), actor: .user)
        #expect(engine.create(event("B", date(2027, 1, 12, 10), date(2027, 1, 12, 11)), actor: .user).isCompleted)
    }

    @Test("Conflicts can be accepted explicitly")
    func allowOverlap() {
        let (engine, store, _) = makeEngine()
        _ = engine.create(event("A", date(2027, 1, 12, 9), date(2027, 1, 12, 10)), actor: .user)
        #expect(engine.create(event("B", date(2027, 1, 12, 9, 30), date(2027, 1, 12, 11)), actor: .user, allowOverlaps: true).isCompleted)
        #expect(store.activities(includeDeleted: false).count == 2)
    }

    @Test("Tasks and deadlines never conflict with events")
    func tasksDoNotConflict() {
        let (engine, _, _) = makeEngine()
        _ = engine.create(event("A", date(2027, 1, 12, 9), date(2027, 1, 12, 10)), actor: .user)
        let deadline = Activity(title: "Essay", kind: .deadline, dueDate: date(2027, 1, 12, 9, 30), timeZoneID: newOrleans.identifier)
        #expect(engine.create(deadline, actor: .user).isCompleted)
    }

    @Test("A recurring series conflicts with an event on a later occurrence")
    func recurringConflict() {
        let (engine, _, _) = makeEngine()
        var course = event("Accounting", date(2027, 1, 11, 9), date(2027, 1, 11, 10, 15))
        course.recurrence = RecurrenceRule(frequency: .weekly, weekdays: [2, 4], until: date(2027, 5, 15))
        _ = engine.create(course, actor: .user)
        let outcome = engine.create(event("Dentist", date(2027, 3, 3, 9, 30), date(2027, 3, 3, 10)), actor: .user)
        #expect(outcome.conflictList.count == 1)
    }

    @Test("Pauses skip occurrences, such as Spring Break")
    func pauses() {
        let (engine, _, _) = makeEngine()
        var course = event("Accounting", date(2027, 1, 11, 9), date(2027, 1, 11, 10, 15))
        let springBreak = DateInterval(start: date(2027, 3, 8), end: date(2027, 3, 13))
        course.recurrence = RecurrenceRule(frequency: .weekly, weekdays: [2, 4], until: date(2027, 5, 15),
                                           pauses: [.init(name: "Spring Break", interval: springBreak)])
        _ = engine.create(course, actor: .user)
        #expect(engine.occurrences(in: springBreak).isEmpty)
        #expect(engine.occurrences(in: DateInterval(start: date(2027, 3, 15), end: date(2027, 3, 20))).count == 2)
    }

    @Test("Recurrence keeps wall-clock time across the DST change")
    func dst() {
        let (engine, _, _) = makeEngine()
        var course = event("Accounting", date(2027, 3, 8, 9), date(2027, 3, 8, 10))
        course.recurrence = RecurrenceRule(frequency: .weekly)
        _ = engine.create(course, actor: .user)
        // US DST starts on 14 March 2027.
        let next = engine.occurrences(in: DateInterval(start: date(2027, 3, 15), end: date(2027, 3, 16))).first!
        #expect(next.start == date(2027, 3, 15, 9))
    }

    @Test("Monthly, yearly, interval and count rules")
    func ruleKinds() {
        let (engine, _, _) = makeEngine()
        var rent = event("Rent", date(2027, 1, 5, 10), nil)
        rent.recurrence = RecurrenceRule(frequency: .monthly, count: 3)
        _ = engine.create(rent, actor: .user)
        var birthday = event("Birthday", date(2027, 2, 20, 12), nil)
        birthday.recurrence = RecurrenceRule(frequency: .yearly)
        _ = engine.create(birthday, actor: .user)
        var run = event("Long run", date(2027, 1, 11, 7), date(2027, 1, 11, 8))
        run.recurrence = RecurrenceRule(frequency: .daily, interval: 3)
        _ = engine.create(run, actor: .user, allowOverlaps: true)

        let year = DateInterval(start: date(2027, 1, 1), end: date(2028, 12, 31))
        let all = engine.occurrences(in: year)
        #expect(all.filter { $0.activity.title == "Rent" }.count == 3)
        #expect(all.filter { $0.activity.title == "Birthday" }.count == 2)
        let jan = engine.occurrences(in: DateInterval(start: date(2027, 1, 11), end: date(2027, 1, 21)))
        #expect(jan.filter { $0.activity.title == "Long run" }.map(\.start) == [date(2027, 1, 11, 7), date(2027, 1, 14, 7), date(2027, 1, 17, 7), date(2027, 1, 20, 7)])
    }

    @Test("Rescheduling one occurrence moves only that one")
    func rescheduleOccurrence() {
        let (engine, _, _) = makeEngine()
        var course = event("Accounting", date(2027, 1, 11, 9), date(2027, 1, 11, 10, 15))
        course.recurrence = RecurrenceRule(frequency: .weekly, weekdays: [2, 4])
        let series = engine.create(course, actor: .user).savedActivity!
        #expect(engine.rescheduleOccurrence(seriesID: series.id, originalStart: date(2027, 1, 13, 9),
                                            newStart: date(2027, 1, 13, 14), newEnd: date(2027, 1, 13, 15, 15), actor: .user).isCompleted)
        let week = engine.occurrences(in: DateInterval(start: date(2027, 1, 11), end: date(2027, 1, 18)))
        #expect(week.map(\.start) == [date(2027, 1, 11, 9), date(2027, 1, 13, 14)])
        #expect(week.last?.isRescheduledException == true)
    }

    @Test("Free slots respect existing events and allowed spans")
    func freeSlots() {
        let (engine, _, _) = makeEngine()
        _ = engine.create(event("Lunch", date(2027, 1, 12, 12), date(2027, 1, 12, 13)), actor: .user)
        _ = engine.create(event("Lab", date(2027, 1, 12, 15), date(2027, 1, 12, 17, 30)), actor: .user)
        let afternoon = DateInterval(start: date(2027, 1, 12, 12), end: date(2027, 1, 12, 19))
        let gaps = engine.freeSlots(in: afternoon, duration: 3600)
        #expect(gaps == [DateInterval(start: date(2027, 1, 12, 13), end: date(2027, 1, 12, 15)),
                         DateInterval(start: date(2027, 1, 12, 17, 30), end: date(2027, 1, 12, 19))])
        // Gym closes at 20:00 and opens at 18:00.
        let open = [DateInterval(start: date(2027, 1, 12, 18), end: date(2027, 1, 12, 20))]
        #expect(engine.freeSlots(in: afternoon, duration: 3600, allowedSpans: open) == [DateInterval(start: date(2027, 1, 12, 18), end: date(2027, 1, 12, 19))])
    }

    @Test("Deleting a category keeps its activities")
    func deleteCategoryKeepsActivities() {
        let (engine, store, _) = makeEngine()
        let work = store.categoryNamed("Work")
        let shift = engine.create(event("Shift", date(2027, 1, 12, 9), date(2027, 1, 12, 13), category: work.id), actor: .user).savedActivity!
        #expect(engine.deleteCategory(work.id, actor: .user).isCompleted)
        #expect(store.activity(id: shift.id)?.categoryID == nil)
        #expect(store.activity(id: shift.id)?.isDeleted == false)
        #expect(store.category(id: work.id)?.deletedAt != nil)
    }

    @Test("Delete is soft and can be undone")
    func deleteAndUndo() {
        let (engine, store, _) = makeEngine()
        let item = engine.create(event("Dentist", date(2027, 1, 14, 10), date(2027, 1, 14, 11)), actor: .user).savedActivity!
        let deletion = engine.delete(item.id, actor: .assistant)
        #expect(deletion.isCompleted)
        #expect(store.activity(id: item.id)?.isDeleted == true)
        #expect(engine.occurrences(in: DateInterval(start: date(2027, 1, 14), end: date(2027, 1, 15))).isEmpty)
        #expect(engine.undo(batchID: deletion.receipt!.batchID, actor: .user).isCompleted)
        #expect(store.activity(id: item.id)?.isDeleted == false)
    }

    @Test("Undo of a creation is checked like any change and removes the item")
    func undoCreate() {
        let (engine, store, _) = makeEngine()
        let created = engine.create(event("Dentist", date(2027, 1, 14, 10), date(2027, 1, 14, 11)), actor: .assistant)
        #expect(engine.undo(batchID: created.receipt!.batchID, actor: .user).isCompleted)
        #expect(store.activities(includeDeleted: false).isEmpty)
    }

    @Test("Undo that would recreate an overlap reports the conflict")
    func undoConflicts() {
        let (engine, _, _) = makeEngine()
        let gym = engine.create(event("Gym", date(2027, 1, 12, 17), date(2027, 1, 12, 18)), actor: .user).savedActivity!
        let move = engine.move(gym.id, toStart: date(2027, 1, 12, 19), actor: .assistant)
        _ = engine.create(event("Haircut", date(2027, 1, 12, 17), date(2027, 1, 12, 18)), actor: .user)
        let outcome = engine.undo(batchID: move.receipt!.batchID, actor: .user)
        #expect(outcome.conflictList.count == 1)
    }

    @Test("Completing a task and reopening it")
    func completion() {
        let (engine, store, _) = makeEngine()
        let task = engine.create(Activity(title: "Buy notebook", kind: .task, timeZoneID: newOrleans.identifier), actor: .user).savedActivity!
        #expect(engine.setCompleted(task.id, true, actor: .user).isCompleted)
        #expect(store.activity(id: task.id)?.status == .completed)
        #expect(engine.setCompleted(task.id, false, actor: .user).isCompleted)
        #expect(store.activity(id: task.id)?.completedAt == nil)
        let gym = engine.create(event("Gym", date(2027, 1, 12, 17), nil), actor: .user).savedActivity!
        #expect(engine.setCompleted(gym.id, true, actor: .user) == .invalid(.notATask))
    }

    @Test("Scheduling a task keeps its due date")
    func schedulingTaskKeepsDue() {
        let (engine, _, _) = makeEngine()
        let due = date(2027, 1, 20, 23, 59)
        let task = engine.create(Activity(title: "Essay", kind: .task, dueDate: due, timeZoneID: newOrleans.identifier), actor: .user).savedActivity!
        let scheduled = engine.update(task.id, actor: .user) {
            $0.start = date(2027, 1, 15, 14)
            $0.end = date(2027, 1, 15, 16)
        }.savedActivity!
        #expect(scheduled.dueDate == due)
        #expect(scheduled.kind == .task)
    }

    @Test("Alert hierarchy: activity over category over general")
    func alertHierarchy() {
        let prefs = UserPreferences()
        var category = ActivityCategory(name: "Training", colorHex: "#FF3B30")
        category.alerts = AlertOverride(rules: [AlertRule(trigger: .minutesBefore(15), mode: .sound)])
        var activity = Activity(title: "Tennis", kind: .event, start: Date())
        #expect(NotificationPlanner.rules(for: activity, category: nil, preferences: prefs) == [.standard])
        activity.categoryID = category.id
        #expect(NotificationPlanner.rules(for: activity, category: category, preferences: prefs).first?.trigger == .minutesBefore(15))
        activity.alerts = .noAlerts
        #expect(NotificationPlanner.rules(for: activity, category: category, preferences: prefs).isEmpty)
    }

    @Test("Wake-up alarm is separate from the event it serves")
    func linkedAlarm() {
        let (engine, _, _) = makeEngine(now: date(2027, 1, 11, 20))
        let van = engine.create(event("Van to training", date(2027, 1, 12, 6), nil), actor: .assistant).savedActivity!
        var wake = Activity(title: "Wake up", kind: .alarm, start: date(2027, 1, 12, 5, 50), timeZoneID: newOrleans.identifier, anchor: .floating)
        wake.linkedActivityID = van.id
        wake.alerts = AlertOverride(rules: [AlertRule(trigger: .minutesBefore(0), mode: .persistentAlarm)])
        _ = engine.create(wake, actor: .assistant)
        let alerts = engine.plannedAlerts()
        #expect(alerts.contains { $0.mode == .persistentAlarm && $0.fireDate == date(2027, 1, 12, 5, 50) })
        #expect(alerts.contains { $0.mode == .sound && $0.fireDate == date(2027, 1, 12, 5, 55) })
    }

    @Test("Alert planning is capped for the iOS 64-notification limit")
    func alertCap() {
        let (engine, _, _) = makeEngine(now: date(2027, 1, 11, 0))
        var hourly = event("Ping", date(2027, 1, 11, 9), date(2027, 1, 11, 9, 10))
        hourly.recurrence = RecurrenceRule(frequency: .daily)
        hourly.alerts = AlertOverride(rules: (1...10).map { AlertRule(trigger: .minutesBefore($0 * 5), mode: .silent) })
        _ = engine.create(hourly, actor: .user)
        let alerts = engine.plannedAlerts()
        #expect(alerts.count == 64)
        #expect(alerts == alerts.sorted { $0.fireDate < $1.fireDate })
    }
}
