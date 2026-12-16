import SwiftUI
import Charts
import ABBOCore

/// Statistics by period and goals with progress (spec §56 to §58). Goals never change the calendar.
struct StatsGoalsView: View {
    @Environment(AppModel.self) private var model
    @State private var period = GoalPeriod.week
    @State private var offset = 0
    @State private var editingGoal: Goal?

    var body: some View {
        let interval = currentInterval
        let report = StatisticsCalculator.report(activities: activities, history: model.store.history(),
                                                 period: interval, now: Date(), timeZone: model.preferences.timeZone)
        ScrollView {
            VStack(alignment: .leading, spacing: ABBOSpacing.l) {
                HStack {
                    Text("Statistics & Goals").font(ABBOFont.title)
                    Spacer()
                    ChipPicker(options: [("Week", GoalPeriod.week), ("Month", .month), ("Year", .year)], selection: $period)
                        .onChange(of: period) { _, _ in offset = 0 }
                }
                HStack {
                    Button { offset -= 1 } label: { Image(systemName: "chevron.left") }.accessibilityLabel("Previous period")
                    Text(label(interval)).font(ABBOFont.headline).frame(minWidth: 220)
                    Button { offset += 1 } label: { Image(systemName: "chevron.right") }.accessibilityLabel("Next period")
                    if offset != 0 { Button("Current") { offset = 0 } }
                }
                .buttonStyle(.borderless)

                LazyVGrid(columns: [GridItem(.adaptive(minimum: 160), spacing: ABBOSpacing.m)], spacing: ABBOSpacing.m) {
                    StatTile(title: "Scheduled", value: formatHours(report.scheduledHours))
                    StatTile(title: "Free time", value: formatHours(report.freeHours))
                    StatTile(title: "Activities", value: "\(report.activityCount)")
                    StatTile(title: "Tasks done", value: "\(report.tasksCompleted) of \(report.tasksCompleted + report.tasksOpen)")
                    StatTile(title: "Overdue", value: "\(report.tasksOverdue)")
                    StatTile(title: "Deadlines met", value: "\(report.deadlinesMet)", detail: report.deadlinesMissed > 0 ? "\(report.deadlinesMissed) missed" : nil)
                    StatTile(title: "Cancelled", value: "\(report.cancelledCount)")
                    StatTile(title: "Moved", value: "\(report.rescheduledCount)")
                }

                let rows = categoryRows(report)
                if !rows.isEmpty {
                    Card {
                        Text("Time by category").font(ABBOFont.headline)
                        Chart(rows, id: \.name) { row in
                            BarMark(x: .value("Hours", row.hours), y: .value("Category", row.name))
                                .foregroundStyle(row.color)
                                .annotation(position: .trailing) {
                                    Text(formatHours(row.hours)).font(ABBOFont.caption).foregroundStyle(ABBOColor.secondaryText)
                                }
                        }
                        .chartXAxis(.hidden)
                        .frame(height: CGFloat(rows.count) * 32 + 10)
                    }
                }

                HStack {
                    Text("Goals").font(ABBOFont.title)
                    Spacer()
                    Button("Add goal") {
                        editingGoal = Goal(title: "", categoryIDs: [], measure: .scheduled, period: period, unit: .hours, target: 5)
                    }
                    .buttonStyle(SecondaryButtonStyle())
                }
                if goals.isEmpty {
                    Text("No goals yet. Goals only measure progress; ABBO never adds or moves anything to reach them.")
                        .font(ABBOFont.callout).foregroundStyle(ABBOColor.secondaryText)
                }
                ForEach(goals) { goal in
                    GoalRow(goal: goal, progress: progress(goal)) { editingGoal = goal }
                }
            }
            .padding(ABBOSpacing.l)
            .frame(maxWidth: 900, alignment: .leading)
        }
        .sheet(item: $editingGoal) { goal in GoalEditor(goal: goal) }
    }

    private var activities: [Activity] { _ = model.revision; return model.store.activities(includeDeleted: true) }

    private var goals: [Goal] {
        _ = model.revision
        return model.store.records(Goal.self, kind: .goal).filter { $0.deletedAt == nil }.sorted { $0.createdAt < $1.createdAt }
    }

    private var currentInterval: DateInterval {
        let component: Calendar.Component = period == .week ? .weekOfYear : period == .month ? .month : .year
        let date = model.calendar.date(byAdding: component, value: offset, to: Date()) ?? Date()
        return StatisticsCalculator.period(period, containing: date, timeZone: model.preferences.timeZone, firstWeekday: model.preferences.firstWeekday)
    }

    private func progress(_ goal: Goal) -> GoalProgress {
        let interval = StatisticsCalculator.period(goal.period, containing: Date(), timeZone: model.preferences.timeZone, firstWeekday: model.preferences.firstWeekday)
        return StatisticsCalculator.progress(of: goal, activities: activities, period: interval, timeZone: model.preferences.timeZone)
    }

    private func label(_ interval: DateInterval) -> String {
        let format = model.format
        switch period {
        case .week: return "\(format.day(interval.start, style: "d MMM")) – \(format.day(interval.end.addingTimeInterval(-1), style: "d MMM yyyy"))"
        case .month: return format.day(interval.start, style: "MMMM yyyy")
        case .year: return format.day(interval.start, style: "yyyy")
        }
    }

    private struct CategoryRow { var name: String; var hours: Double; var color: Color }

    private func categoryRows(_ report: StatisticsReport) -> [CategoryRow] {
        report.hoursByCategory.compactMap { key, value in
            guard value > 0 else { return nil }
            let category = UUID(uuidString: key).flatMap { model.category($0) }
            return CategoryRow(name: category?.name ?? "No category", hours: value, color: category.map { Color(hex: $0.colorHex) } ?? .gray)
        }
        .sorted { $0.hours > $1.hours }
    }
}

func formatHours(_ value: Double) -> String {
    let total = Int((value * 60).rounded())
    let h = total / 60, m = total % 60
    if h == 0 { return "\(m) min" }
    return m == 0 ? "\(h) h" : "\(h) h \(m) min"
}

private struct StatTile: View {
    let title: String
    let value: String
    var detail: String?

    var body: some View {
        Card {
            Text(title).font(ABBOFont.caption).foregroundStyle(ABBOColor.secondaryText)
            Text(value).font(.system(size: 24, weight: .semibold)).monospacedDigit()
            if let detail { Text(detail).font(ABBOFont.caption).foregroundStyle(ABBOColor.error) }
        }
        .accessibilityElement(children: .combine)
    }
}

private struct GoalRow: View {
    @Environment(AppModel.self) private var model
    let goal: Goal
    let progress: GoalProgress
    let edit: () -> Void

    var body: some View {
        let color = goal.categoryIDs.first.flatMap { model.category($0) }.map { Color(hex: $0.colorHex) } ?? ABBOColor.primaryText
        Card {
            HStack {
                Text(goal.title).font(ABBOFont.headline)
                Spacer()
                Text(valueText).font(ABBOFont.callout).monospacedDigit()
                Button("Edit", action: edit).buttonStyle(.borderless)
            }
            ProgressView(value: progress.fraction).tint(color)
            Text(subtitle).font(ABBOFont.caption).foregroundStyle(ABBOColor.secondaryText)
        }
    }

    private var valueText: String {
        switch goal.unit {
        case .hours: return "\(formatHours(progress.value)) / \(formatHours(goal.target))"
        case .sessions: return "\(Int(progress.value)) / \(Int(goal.target)) sessions"
        }
    }

    private var subtitle: String {
        let names = goal.categoryIDs.compactMap { model.category($0)?.name }
        let scope = names.isEmpty ? "all categories" : names.joined(separator: ", ")
        let measure = goal.measure == .completed ? "completed" : "scheduled"
        return "This \(goal.period.rawValue), \(measure), \(scope)"
    }
}

private struct GoalEditor: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State var goal: Goal

    var body: some View {
        Form {
            TextField("Name", text: $goal.title, prompt: Text("e.g. Gym 4 times a week"))
            Picker("Period", selection: $goal.period) {
                Text("Week").tag(GoalPeriod.week); Text("Month").tag(GoalPeriod.month); Text("Year").tag(GoalPeriod.year)
            }
            Picker("Count", selection: $goal.unit) {
                Text("Hours").tag(GoalUnit.hours); Text("Sessions").tag(GoalUnit.sessions)
            }
            Picker("What counts", selection: $goal.measure) {
                Text("Planned in the calendar").tag(GoalMeasure.scheduled)
                Text("Only items marked done").tag(GoalMeasure.completed)
            }
            TextField("Target", value: $goal.target, format: .number)
            Section("Categories (none selected = all)") {
                ForEach(model.categories, id: \.id) { category in
                    Toggle(isOn: Binding(get: { goal.categoryIDs.contains(category.id) }, set: { on in
                        if on { goal.categoryIDs.append(category.id) } else { goal.categoryIDs.removeAll { $0 == category.id } }
                    })) {
                        HStack { CategoryDot(color: Color(hex: category.colorHex)); Text(category.name) }
                    }
                }
            }
            HStack {
                Button("Delete goal", role: .destructive) {
                    goal.deletedAt = Date()
                    try? model.store.saveRecords([goal], kind: .goal)
                    model.changed()
                    dismiss()
                }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") {
                    try? model.store.saveRecords([goal], kind: .goal)
                    model.changed()
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(goal.title.trimmingCharacters(in: .whitespaces).isEmpty || goal.target <= 0)
            }
        }
        .formStyle(.grouped)
        .frame(width: 440, height: 560)
    }
}
