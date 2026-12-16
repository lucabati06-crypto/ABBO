import SwiftUI
import ABBOCore

/// Search across activities, chat, files and changes (spec §55).
struct SearchView: View {
    @Environment(AppModel.self) private var model
    @State private var scope = SearchScope.all
    @State private var categoryID: UUID?
    @FocusState private var focused: Bool

    var body: some View {
        @Bindable var model = model
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: ABBOSpacing.m) {
                HStack {
                    Image(systemName: "magnifyingglass").foregroundStyle(ABBOColor.secondaryText)
                    TextField("Search activities, messages, files and changes", text: $model.searchQuery)
                        .textFieldStyle(.plain)
                        .font(ABBOFont.headline)
                        .focused($focused)
                }
                .padding(12)
                .background(RoundedRectangle(cornerRadius: ABBOSpacing.cornerSmall).stroke(ABBOColor.border))
                HStack {
                    ChipPicker(options: [("All", SearchScope.all), ("Activities", .activities), ("Chat", .chat), ("Files", .files), ("Changes", .changes)],
                               selection: $scope)
                    Spacer()
                    Picker("Category", selection: $categoryID) {
                        Text("Any category").tag(UUID?.none)
                        ForEach(model.categories, id: \.id) { Text($0.name).tag(Optional($0.id)) }
                    }
                    .frame(width: 180)
                }
            }
            .padding(ABBOSpacing.l)
            Divider()
            let results = self.results
            if model.searchQuery.trimmingCharacters(in: .whitespaces).isEmpty {
                ContentUnavailableView("Search ABBO", systemImage: "magnifyingglass", description: Text("Type a word, a category or a place."))
            } else if results.isEmpty {
                ContentUnavailableView.search(text: model.searchQuery)
            } else {
                List(results) { result in
                    ResultRow(result: result)
                }
            }
        }
        .onAppear { focused = true }
    }

    private var results: [SearchResult] {
        _ = model.revision
        let store = model.store
        return SearchEngine.search(model.searchQuery, scope: scope, categoryID: categoryID,
                                   activities: store.activities(includeDeleted: false),
                                   messages: model.messages,
                                   files: store.records(Attachment.self, kind: .attachment),
                                   history: store.history(),
                                   categories: model.categories)
            .sorted { $0.date > $1.date }
    }
}

private struct ResultRow: View {
    @Environment(AppModel.self) private var model
    let result: SearchResult

    var body: some View {
        Button(action: open) {
            HStack(spacing: ABBOSpacing.s) {
                icon.frame(width: 20)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).lineLimit(1)
                    Text(subtitle).font(ABBOFont.caption).foregroundStyle(ABBOColor.secondaryText).lineLimit(1)
                }
                Spacer()
                Text(model.format.day(result.date, style: "d MMM yyyy")).font(ABBOFont.caption).foregroundStyle(ABBOColor.secondaryText)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder private var icon: some View {
        switch result {
        case .activity(let a): CategoryDot(color: model.color(for: a))
        case .message: Image(systemName: "bubble.left")
        case .file: Image(systemName: "doc")
        case .change: Image(systemName: "clock.arrow.circlepath")
        }
    }

    private var title: String {
        switch result {
        case .activity(let a): return a.title
        case .message(let m): return m.text
        case .file(let f): return f.fileName
        case .change(let h): return (h.after ?? h.before)?.title ?? "Settings"
        }
    }

    private var subtitle: String {
        switch result {
        case .activity(let a):
            let category = model.category(a.categoryID)?.name ?? "No category"
            if let start = a.start { return "\(category) · \(model.format.time(start))" }
            return category
        case .message(let m): return m.role == .user ? "You wrote" : "ABBO replied"
        case .file(let f): return ByteCountFormatter.string(fromByteCount: Int64(f.byteCount), countStyle: .file)
        case .change(let h): return "\(HistoryText.actor(h.actor)) · \(HistoryText.summary(h, format: model.format))"
        }
    }

    private func open() {
        switch result {
        case .activity(let a): model.reveal(activityID: a.id); model.edit(activityID: a.id)
        case .message(let m): model.highlightedMessageID = m.id; model.selection = .chat
        case .file(let f): NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: f.storedPath)])
        case .change: model.selection = .history
        }
    }
}
