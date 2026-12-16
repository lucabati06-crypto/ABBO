import Foundation
import Testing
@testable import ABBOCore

@MainActor
@Suite("Import, Canvas, statistics, search")
struct IntegrationTests {
    @Test("ICS parsing: timed, all-day, recurring with exclusions")
    func ics() {
        let text = """
        BEGIN:VCALENDAR\r
        BEGIN:VEVENT\r
        UID:abc-1\r
        SUMMARY:Managerial Accounting\r
        DTSTART;TZID=America/Chicago:20270111T090000\r
        DTEND;TZID=America/Chicago:20270111T101500\r
        RRULE:FREQ=WEEKLY;BYDAY=MO,WE;UNTIL=20270515T235900Z\r
        EXDATE;TZID=America/Chicago:20270113T090000\r
        LOCATION:Miller Hall\\, 205\r
        END:VEVENT\r
        BEGIN:VEVENT\r
        SUMMARY:Spring Break\r
        DTSTART;VALUE=DATE:20270308\r
        DTEND;VALUE=DATE:20270313\r
        END:VEVENT\r
        BEGIN:VEVENT\r
        SUMMARY:Call\r
        DTSTART:20270112T150000Z\r
        DURATION:PT30M\r
        END:VEVENT\r
        END:VCALENDAR
        """
        let events = ICSParser.parse(text, defaultTimeZone: newOrleans)
        #expect(events.count == 3)
        let course = events[0].toActivity(source: .fileImport)
        #expect(course.start == date(2027, 1, 11, 9))
        #expect(course.recurrence?.weekdays == [2, 4])
        #expect(course.exceptions.first?.originalStart == date(2027, 1, 13, 9))
        #expect(course.location == "Miller Hall, 205")
        let breakDays = events[1].toActivity(source: .fileImport)
        #expect(breakDays.kind == .allDayEvent)
        #expect(breakDays.endDay == LocalDate(year: 2027, month: 3, day: 12))
        #expect(events[2].end?.timeIntervalSince(events[2].start!) == 1800)

        let (engine, _, _) = makeEngine()
        _ = engine.create(course, actor: .user)
        #expect(engine.occurrences(in: DateInterval(start: date(2027, 1, 11), end: date(2027, 1, 18))).count == 1)
    }

    @Test("Canvas reconciliation: import, no duplicate, update, respect manual edits and deletions")
    func canvas() {
        let (engine, store, _) = makeEngine()
        let assignments = store.categoryNamed("Assignments").id
        let item = CanvasItem(externalID: "42", title: "Case study 1", courseName: "ACCT 3100", due: date(2027, 1, 20, 23, 59))

        let first = CanvasReconciler.plan(items: [item], known: [], activities: [], assignmentsCategoryID: assignments, timeZone: newOrleans, now: Date())
        guard case .importNew(let activity, _) = first.actions[0].action else { Issue.record("Expected import"); return }
        #expect(activity.kind == .deadline)
        #expect(activity.categoryID == assignments)
        _ = engine.create(activity, actor: .canvas)
        var known = first.updatedItems

        let again = CanvasReconciler.plan(items: [item], known: known, activities: store.activities(includeDeleted: true), assignmentsCategoryID: assignments, timeZone: newOrleans, now: Date())
        #expect(again.actions[0].action == .unchanged)

        var moved = item
        moved.due = date(2027, 1, 22, 23, 59)
        let update = CanvasReconciler.plan(items: [moved], known: known, activities: store.activities(includeDeleted: true), assignmentsCategoryID: assignments, timeZone: newOrleans, now: Date())
        guard case .updateDue(let id, let due, _) = update.actions[0].action else { Issue.record("Expected update"); return }
        #expect(id == activity.id && due == moved.due)

        // The user edits the due date by hand; Canvas then changes it again: ask, don't overwrite.
        _ = engine.update(activity.id, actor: .user) { $0.dueDate = date(2027, 1, 25, 12) }
        let clash = CanvasReconciler.plan(items: [moved], known: known, activities: store.activities(includeDeleted: true), assignmentsCategoryID: assignments, timeZone: newOrleans, now: Date())
        if case .askUser = clash.actions[0].action {} else { Issue.record("Expected askUser, got \(clash.actions[0].action)") }

        // The user deletes it: never re-imported.
        _ = engine.delete(activity.id, actor: .user)
        known = clash.updatedItems
        let removed = CanvasReconciler.plan(items: [moved], known: known, activities: store.activities(includeDeleted: true), assignmentsCategoryID: assignments, timeZone: newOrleans, now: Date())
        if case .userRemoved = removed.actions[0].action {} else { Issue.record("Expected userRemoved") }
        let later = CanvasReconciler.plan(items: [moved], known: removed.updatedItems, activities: store.activities(includeDeleted: true), assignmentsCategoryID: assignments, timeZone: newOrleans, now: Date())
        #expect(later.actions[0].action == .unchanged)
    }

    @Test("Statistics: overlaps not double counted, scheduled not completed")
    func statistics() {
        let (engine, store, clock) = makeEngine(now: date(2027, 1, 11, 8))
        let uni = store.categoryNamed("University").id
        _ = engine.create(event("Lecture", date(2027, 1, 12, 9), date(2027, 1, 12, 11), category: uni), actor: .user)
        _ = engine.create(event("Study group", date(2027, 1, 12, 10), date(2027, 1, 12, 12), category: uni), actor: .user, allowOverlaps: true)
        let task = engine.create(Activity(title: "Essay", kind: .deadline, dueDate: date(2027, 1, 14, 23, 59), timeZoneID: newOrleans.identifier), actor: .user).savedActivity!
        _ = engine.setCompleted(task.id, true, actor: .user)
        clock.current = date(2027, 1, 16, 12)
        let week = StatisticsCalculator.period(.week, containing: date(2027, 1, 12), timeZone: newOrleans, firstWeekday: 2)
        let report = StatisticsCalculator.report(activities: store.activities(includeDeleted: true), history: store.history(), period: week, now: clock.current, timeZone: newOrleans)
        #expect(report.scheduledHours == 3)
        #expect(report.hoursByCategory[uni.uuidString] == 3)
        #expect(report.sessionsByCategory[uni.uuidString] == 2)
        #expect(report.tasksCompleted == 1)
        #expect(report.deadlinesMet == 1)

        let goal = Goal(title: "Study", categoryIDs: [uni], measure: .scheduled, period: .week, unit: .hours, target: 8)
        #expect(StatisticsCalculator.progress(of: goal, activities: store.activities(includeDeleted: false), period: week, timeZone: newOrleans).value == 3)
    }

    @Test("Search finds activities by category name and messages")
    func search() {
        let (engine, store, _) = makeEngine()
        let uni = store.categoryNamed("University").id
        _ = engine.create(event("Managerial Accounting", date(2027, 1, 13, 9), date(2027, 1, 13, 10), category: uni), actor: .user)
        let messages = [Message(role: .user, text: "Sposta la lezione di accounting")]
        let results = SearchEngine.search("accounting", activities: store.activities(includeDeleted: false), messages: messages, files: [],
                                          history: store.history(), categories: store.categories(includeDeleted: false))
        #expect(results.filter { if case .activity = $0 { return true }; return false }.count == 1)
        #expect(results.filter { if case .message = $0 { return true }; return false }.count == 1)
        let byCategory = SearchEngine.search("universit", scope: .activities, activities: store.activities(includeDeleted: false), messages: [], files: [], history: [], categories: store.categories(includeDeleted: false))
        #expect(byCategory.count == 1)
    }

    @Test("Preferences saved by an older version still decode")
    func oldPreferences() throws {
        let json = #"{"displayName":"Luca","timeZoneID":"America/Chicago","onboardingCompleted":true}"#
        let prefs = try JSONDecoder().decode(UserPreferences.self, from: Data(json.utf8))
        #expect(prefs.displayName == "Luca")
        #expect(prefs.onboardingCompleted)
        #expect(prefs.askForEventDuration)
    }

    @Test("Filters hide nothing from the engine")
    func filters() {
        let training = ActivityCategory(name: "Training", colorHex: "#FF3B30")
        let filter = CategoryFilter(categoryIDs: [training.id], includeUncategorized: false)
        #expect(filter.allows(Activity(title: "A", kind: .event, categoryID: training.id)))
        #expect(!filter.allows(Activity(title: "B", kind: .event)))
        #expect(CategoryFilter.all.allows(Activity(title: "B", kind: .event)))
    }
}

@MainActor
@Suite("Import preview")
struct ImportTests {
    @Test("Preview flags duplicates and conflicts; commit is one undoable batch")
    func importPreview() async {
        let (engine, store, _) = makeEngine()
        _ = engine.create(event("Statistics", date(2027, 1, 12, 9), date(2027, 1, 12, 10)), actor: .user)
        let executor = ToolExecutor(engine: engine)
        var shown: ImportProposal?
        executor.importProposal = { shown = $0 }
        let result = await executor.execute(name: "propose_import", input: ["items": [
            ["title": "Statistics", "kind": "event", "start": "2027-01-12T09:00", "end": "2027-01-12T10:00"],
            ["title": "Finance", "kind": "event", "start": "2027-01-12T09:30", "end": "2027-01-12T10:30"],
            ["title": "Marketing", "kind": "event", "start": "2027-01-13T11:00", "end": "2027-01-13T12:00", "uncertain": true]
        ]], requestID: UUID())
        #expect(result.result["status"]?.string == "preview_shown")
        #expect(store.activities(includeDeleted: false).count == 1)
        let proposal = try! #require(shown)
        #expect(proposal.candidates[0].isDuplicate && !proposal.candidates[0].include)
        #expect(proposal.candidates[1].conflicts == ["Statistics"])
        #expect(proposal.candidates[2].uncertain)

        let committed = ImportPlanner.commit(proposal, engine: engine, allowOverlaps: true)
        #expect(committed.isCompleted)
        #expect(store.activities(includeDeleted: false).count == 3)
        #expect(engine.undo(batchID: committed.receipt!.batchID, actor: .user, allowOverlaps: true).isCompleted)
        #expect(store.activities(includeDeleted: false).count == 1)
    }
}
