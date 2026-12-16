import Foundation
@testable import ABBOCore

/// A controllable clock and helpers for building dates in a fixed zone.
@MainActor
final class TestClock {
    var current: Date
    init(_ date: Date) { current = date }
    func advance(minutes: Int) { current = current.addingTimeInterval(TimeInterval(minutes * 60)) }
}

let newOrleans = TimeZone(identifier: "America/Chicago")!
let rome = TimeZone(identifier: "Europe/Rome")!

func date(_ y: Int, _ m: Int, _ d: Int, _ h: Int = 0, _ min: Int = 0, in zone: TimeZone = newOrleans) -> Date {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = zone
    return calendar.date(from: DateComponents(year: y, month: m, day: d, hour: h, minute: min))!
}

@MainActor
func makeEngine(now: Date = date(2027, 1, 11, 8)) -> (CalendarEngine, InMemoryCalendarStore, TestClock) {
    let clock = TestClock(now)
    let store = InMemoryCalendarStore(preferences: UserPreferences(displayName: "Luca", timeZoneID: newOrleans.identifier))
    for category in ActivityCategory.defaults(now: now) { try! store.save(category) }
    let engine = CalendarEngine(store: store, now: { clock.current })
    return (engine, store, clock)
}

func event(_ title: String, _ start: Date, _ end: Date?, category: UUID? = nil, zone: TimeZone = newOrleans) -> Activity {
    Activity(title: title, kind: .event, start: start, end: end, timeZoneID: zone.identifier, categoryID: category)
}

extension OperationOutcome {
    var savedActivity: Activity? { receipt?.activities.first }
    var conflictList: [Conflict] {
        if case .conflicts(let list) = self { return list }
        return []
    }
}

extension InMemoryCalendarStore {
    func categoryNamed(_ name: String) -> ActivityCategory {
        categories(includeDeleted: false).first { $0.name == name }!
    }
}
