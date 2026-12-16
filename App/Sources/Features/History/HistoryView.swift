import SwiftUI
import ABBOCore

/// Every change with who made it, and undo (spec §52, §53).
struct HistoryView: View {
    @Environment(AppModel.self) private var model
    @State private var actor: ChangeActor?

    var body: some View {
        let batches = grouped
        VStack(spacing: 0) {
            HStack {
                Text("History").font(ABBOFont.title)
                Spacer()
                Picker("Made by", selection: $actor) {
                    Text("Everyone").tag(ChangeActor?.none)
                    Text("You").tag(Optional(ChangeActor.user))
                    Text("Chat").tag(Optional(ChangeActor.assistant))
                    Text("Canvas").tag(Optional(ChangeActor.canvas))
                }
                .frame(width: 200)
            }
            .padding(ABBOSpacing.l)
            if batches.isEmpty {
                ContentUnavailableView("No changes yet", systemImage: "clock.arrow.circlepath", description: Text("Everything you or ABBO change appears here and can be undone."))
            } else {
                List {
                    ForEach(batches, id: \.0) { batch, entries in
                        BatchRow(batchID: batch, entries: entries)
                    }
                }
            }
        }
    }

    private var grouped: [(UUID, [HistoryEntry])] {
        _ = model.revision
        var order: [UUID] = []
        var map: [UUID: [HistoryEntry]] = [:]
        for entry in model.store.history().sorted(by: { $0.timestamp > $1.timestamp }) {
            if let actor, entry.actor != actor { continue }
            if map[entry.batchID] == nil { order.append(entry.batchID) }
            map[entry.batchID, default: []].append(entry)
        }
        return order.prefix(300).map { ($0, map[$0] ?? []) }
    }
}

private struct BatchRow: View {
    @Environment(AppModel.self) private var model
    let batchID: UUID
    let entries: [HistoryEntry]

    var body: some View {
        let first = entries[0]
        let undone = entries.allSatisfy { $0.undoneBy != nil }
        let isUndo = entries.contains { $0.reverts != nil }
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(entries) { entry in
                    HStack(spacing: ABBOSpacing.s) {
                        if let activity = entry.after ?? entry.before {
                            CategoryDot(color: model.color(for: activity), size: 8)
                            Text(activity.title).strikethrough(entry.undoneBy != nil)
                        } else {
                            Text(entry.action == .preferencesChanged ? "Settings" : "Category")
                        }
                        Text(HistoryText.summary(entry, format: model.format))
                            .foregroundStyle(ABBOColor.secondaryText)
                    }
                    .font(ABBOFont.callout)
                }
                Text("\(HistoryText.actor(first.actor)) · \(model.format.day(first.timestamp, style: "d MMM yyyy")) \(model.format.time(first.timestamp))")
                    .font(ABBOFont.caption).foregroundStyle(ABBOColor.secondaryText)
            }
            Spacer()
            if undone {
                Text("Undone").font(ABBOFont.caption).foregroundStyle(ABBOColor.secondaryText)
            } else if !isUndo, entries.contains(where: { $0.activityID != nil }) {
                Button("Undo") { model.undo(batchID: batchID) }.buttonStyle(SecondaryButtonStyle())
            }
        }
        .padding(.vertical, 4)
    }
}

enum HistoryText {
    @MainActor
    static func summary(_ entry: HistoryEntry, format: Formatters) -> String {
        let when: String = {
            guard let a = entry.after else { return "" }
            if let start = a.start { return " · \(format.day(start, style: "EEE d MMM")) \(format.range(start, a.end))" }
            if let due = a.dueDate { return " · due \(format.day(due, style: "EEE d MMM")) \(format.time(due))" }
            if let day = a.day { return " · \(day.description)" }
            return ""
        }()
        switch entry.action {
        case .created: return "added" + when
        case .updated: return "changed" + when
        case .moved: return "moved" + when
        case .deleted: return "deleted"
        case .restored: return "restored" + when
        case .completed: return "marked done"
        case .reopened: return "marked not done"
        case .occurrenceCancelled: return "one occurrence cancelled" + (entry.occurrenceStart.map { " (\(format.day($0, style: "d MMM")))" } ?? "")
        case .occurrenceRescheduled: return "one occurrence moved" + (entry.occurrenceStart.map { " (was \(format.day($0, style: "d MMM")))" } ?? "")
        case .categoryChanged: return "category changed"
        case .preferencesChanged: return "settings changed"
        case .undone: return "undone"
        }
    }

    static func actor(_ actor: ChangeActor) -> String {
        switch actor {
        case .user: return "You"
        case .assistant: return "Chat"
        case .canvas: return "Canvas"
        case .sync: return "Sync"
        case .system: return "ABBO"
        }
    }
}
