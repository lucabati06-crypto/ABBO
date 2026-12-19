import SwiftUI
import ABBOCore

/// Every change with who made it, and undo (spec §52, §53).
struct HistoryView: View {
    @Environment(AppModel.self) private var model
    @State private var actor: ChangeActor?

    var body: some View {
        @Bindable var model = model
        let batches = grouped
        VStack(spacing: 0) {
            HStack {
                Text("History").font(ABBOFont.title)
                Picker("", selection: $model.historyShowsChats) {
                    Text("Chats").tag(true)
                    Text("Changes").tag(false)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 200)
                Spacer()
                if !model.historyShowsChats {
                Picker("Made by", selection: $actor) {
                    Text("Everyone").tag(ChangeActor?.none)
                    Text("You").tag(Optional(ChangeActor.user))
                    Text("Chat").tag(Optional(ChangeActor.assistant))
                    Text("Canvas").tag(Optional(ChangeActor.canvas))
                }
                .frame(width: 200)
                }
            }
            .padding(ABBOSpacing.l)
            if model.historyShowsChats {
                ChatHistory()
            } else if batches.isEmpty {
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

/// Past chats, one day at a time: the chat itself starts empty every morning.
private struct ChatHistory: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        let days = model.pastChatDays
        if days.isEmpty {
            ContentUnavailableView("No earlier chats", systemImage: "bubble.left.and.bubble.right",
                                   description: Text("Each day the chat starts empty. The conversations of the days before appear here."))
        } else {
            let selected = model.historyChatDay.flatMap { day in days.first { $0.day == day } } ?? days[0]
            HStack(spacing: 0) {
                List(days, id: \.day, selection: Binding(get: { selected.day }, set: { model.historyChatDay = $0 })) { entry in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(model.format.day(entry.day, style: "EEEE d MMMM yyyy").capitalized).font(ABBOFont.callout)
                        Text(entry.messages.first(where: { $0.role == .user })?.text ?? "")
                            .lineLimit(1)
                            .font(ABBOFont.caption).foregroundStyle(ABBOColor.secondaryText)
                    }
                    .tag(entry.day)
                    .padding(.vertical, 2)
                }
                .frame(width: 260)
                Divider()
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: ABBOSpacing.m) {
                            Text(model.format.day(selected.day, style: "EEEE d MMMM yyyy"))
                                .font(ABBOFont.caption).foregroundStyle(ABBOColor.secondaryText)
                                .frame(maxWidth: .infinity)
                            ForEach(selected.messages) { message in
                                MessageRow(message: message, compact: false).id(message.id)
                            }
                        }
                        .padding(ABBOSpacing.l)
                        .frame(maxWidth: 760)
                        .frame(maxWidth: .infinity)
                    }
                    .onAppear { if let id = model.highlightedMessageID { proxy.scrollTo(id, anchor: .center) } }
                    .onChange(of: selected.day) { _, _ in proxy.scrollTo(selected.messages.first?.id, anchor: .top) }
                }
            }
        }
    }
}
