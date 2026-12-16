import Foundation

/// A user-defined grouping with a colour (spec §21). Filters show categories; they never copy activities.
public struct ActivityCategory: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var name: String
    /// Hex colour, such as "#FF3B30".
    public var colorHex: String
    /// ActivityCategory-level alert settings. `nil` inherits the general preference.
    public var alerts: AlertOverride?
    public var sortOrder: Int
    public var createdAt: Date
    public var updatedAt: Date
    public var deletedAt: Date?

    public init(
        id: UUID = UUID(),
        name: String,
        colorHex: String,
        alerts: AlertOverride? = nil,
        sortOrder: Int = 0,
        createdAt: Date = Date(),
        updatedAt: Date = Date(),
        deletedAt: Date? = nil
    ) {
        self.id = id
        self.name = name
        self.colorHex = colorHex
        self.alerts = alerts
        self.sortOrder = sortOrder
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.deletedAt = deletedAt
    }

    /// The starting set from spec §21, all editable.
    public static func defaults(now: Date = Date()) -> [ActivityCategory] {
        let seed: [(String, String)] = [
            ("Training", "#FF3B30"),
            ("Gym", "#FF9500"),
            ("University", "#007AFF"),
            ("Assignments", "#32ADE6"),
            ("Work", "#AF52DE"),
            ("Meals", "#34C759"),
            ("Appointments", "#FFCC00"),
            ("Personal", "#8E8E93")
        ]
        return seed.enumerated().map { index, item in
            ActivityCategory(name: item.0, colorHex: item.1, sortOrder: index, createdAt: now, updatedAt: now)
        }
    }
}
