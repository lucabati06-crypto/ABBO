import Foundation
import FoundationModels
import ABBOCore

/// What Apple's on-device model fills in for one chat message. Free, private, works offline.
@Generable
struct GeneratedCommand {
    @Guide(description: "What the user wants to do", .anyOf(["create", "move", "delete", "complete", "list", "undo", "confirm", "decline", "unknown"]))
    var action: String

    @Guide(description: "Type of a new item. reminder = remind me; alarm = wake me up; deadline = something due by a date; task = something to do without a fixed time; event = everything else", .anyOf(["event", "task", "deadline", "reminder", "alarm", "allDay"]))
    var kind: String

    @Guide(description: "Short title of a new item in the user's language, without day, time or duration words. Empty when not creating.")
    var title: String

    @Guide(description: "For move, delete or complete: the few words that name the existing item, for example 'palestra' or 'dentist'. Empty otherwise.")
    var target: String

    @Guide(description: "Day of the item as YYYY-MM-DD, or empty if not said")
    var date: String

    @Guide(description: "Start time as HH:mm in 24-hour format, or empty if not said")
    var time: String

    @Guide(description: "End time as HH:mm in 24-hour format, or empty if not said")
    var endTime: String

    @Guide(description: "Duration in minutes, 0 if not said")
    var durationMinutes: Int

    @Guide(description: "For move: the new day as YYYY-MM-DD, or empty")
    var newDate: String

    @Guide(description: "For move: the new start time as HH:mm, or empty")
    var newTime: String

    @Guide(description: "One of the user's category names that fits, or empty")
    var category: String

    @Guide(description: "true only if the user clearly means every occurrence of a repeating item")
    var wholeSeries: Bool
}

/// Uses Apple Intelligence (Foundation Models, on device) to understand free text.
/// Dates and times found by the rule parser win, because they are exact; the model adds meaning.
@MainActor
final class AppleIntelligenceInterpreter {
    var isAvailable: Bool {
        if case .available = SystemLanguageModel.default.availability { return true }
        return false
    }

    var statusText: String {
        switch SystemLanguageModel.default.availability {
        case .available:
            return "Apple Intelligence on this Mac"
        case .unavailable(let reason):
            switch reason {
            case .appleIntelligenceNotEnabled: return "Apple Intelligence is turned off"
            case .modelNotReady: return "Apple Intelligence is still downloading"
            case .deviceNotEligible: return "This Mac doesn't support Apple Intelligence"
            @unknown default: return "Apple Intelligence isn't available"
            }
        }
    }

    func interpret(_ text: String, rules: LocalCommand, now: Date, timeZone: TimeZone, categories: [String]) async -> LocalCommand? {
        guard isAvailable else { return nil }
        // Short answers and exact commands are already certain.
        if [.confirm, .decline, .undo, .list, .tooComplex].contains(rules.action) { return nil }

        let formatter = DateFormatter()
        formatter.timeZone = timeZone
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "EEEE yyyy-MM-dd HH:mm"
        let instructions = """
        You turn one message for a personal calendar app into a structured command. Do not answer the user.
        Now it is \(formatter.string(from: now)) in the user's time zone. Resolve words like today, tomorrow, Friday, next week to real dates.
        The user writes in Italian, English or Spanish. Categories: \(categories.joined(separator: ", ")).
        If the message is a question or chit-chat that is not about adding, moving, deleting, completing, listing or undoing calendar items, use action unknown.
        """
        do {
            let session = LanguageModelSession(instructions: instructions)
            let response = try await session.respond(to: text, generating: GeneratedCommand.self)
            return Self.merge(response.content, rules: rules)
        } catch {
            return nil
        }
    }

    static func merge(_ generated: GeneratedCommand, rules: LocalCommand) -> LocalCommand {
        var command = rules
        if let action = LocalCommand.Action(rawValue: generated.action), action != .unknown || rules.action == .unknown {
            command.action = action
        }
        if rules.kind == nil {
            switch generated.kind {
            case "task": command.kind = .task
            case "deadline": command.kind = .deadline
            case "reminder": command.kind = .reminder
            case "alarm": command.kind = .alarm
            case "allDay": command.kind = .allDayEvent
            default: command.kind = .event
            }
        }
        let title = generated.title.trimmingCharacters(in: .whitespaces)
        if !title.isEmpty { command.title = title.prefix(1).uppercased() + title.dropFirst() }
        let target = generated.target.trimmingCharacters(in: .whitespaces)
        if !target.isEmpty { command.target = target }
        if command.categoryName == nil, !generated.category.isEmpty { command.categoryName = generated.category }
        command.wholeSeries = command.wholeSeries || generated.wholeSeries

        command.date = rules.date ?? day(generated.date)
        command.time = rules.time ?? time(generated.time)
        command.endTime = rules.endTime ?? time(generated.endTime)
        command.durationMinutes = rules.durationMinutes ?? (generated.durationMinutes > 0 ? generated.durationMinutes : nil)
        if command.action == .move {
            command.newDate = rules.newDate ?? day(generated.newDate) ?? (rules.action == .move ? nil : day(generated.date))
            command.newTime = rules.newTime ?? time(generated.newTime) ?? (rules.action == .move ? nil : time(generated.time))
            if rules.action != .move { command.date = nil; command.time = nil }
        }
        return command
    }

    private static func day(_ text: String) -> LocalDate? {
        let parts = text.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3, (1...12).contains(parts[1]), (1...31).contains(parts[2]) else { return nil }
        return LocalDate(year: parts[0], month: parts[1], day: parts[2])
    }

    private static func time(_ text: String) -> LocalCommand.TimeOfDay? {
        let parts = text.split(separator: ":").compactMap { Int($0) }
        guard parts.count == 2, (0...23).contains(parts[0]), (0...59).contains(parts[1]) else { return nil }
        return .init(hour: parts[0], minute: parts[1])
    }
}
