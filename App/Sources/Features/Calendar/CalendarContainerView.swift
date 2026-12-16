import SwiftUI
import ABBOCore

/// Calendar screen with Day, Week, Month and Year views (spec §14 to §18) and the chat side panel.
struct CalendarContainerView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        VStack(spacing: 0) {
            header
            Divider()
            Group {
                switch model.calendarMode {
                case .day: DayView()
                case .week: WeekView()
                case .month: MonthView()
                case .year: YearView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(ABBOColor.background)
        .overlay(alignment: .bottomTrailing) {
            if !model.chatPanelOpen {
                Button { model.chatPanelOpen = true } label: {
                    ABBOSphere(state: model.isSending ? .processing : .idle, lineCount: 22)
                        .frame(width: 56, height: 56)
                        .shadow(color: .black.opacity(0.25), radius: 8, y: 3)
                }
                .buttonStyle(.plain)
                .padding(ABBOSpacing.l)
                .help("Talk to ABBO (⌘J)")
                .accessibilityLabel("Open chat with ABBO")
            }
        }
        .inspector(isPresented: $model.chatPanelOpen) {
            ChatView(compact: true)
                .inspectorColumnWidth(min: 300, ideal: 360, max: 480)
        }
    }

    private var header: some View {
        @Bindable var model = model
        return HStack(spacing: ABBOSpacing.m) {
            Text(title).font(ABBOFont.title).lineLimit(1)
            if model.filter.isActive {
                Button {
                    model.filter = .all
                } label: {
                    Label("Filtered", systemImage: "line.3.horizontal.decrease.circle.fill")
                }
                .buttonStyle(SecondaryButtonStyle())
                .help("Showing only some categories. Click to show all.")
            }
            Spacer()
            HStack(spacing: 2) {
                Button { model.step(-1) } label: { Image(systemName: "chevron.left") }
                    .accessibilityLabel("Previous")
                Button("Today") { model.goToToday() }
                Button { model.step(1) } label: { Image(systemName: "chevron.right") }
                    .accessibilityLabel("Next")
            }
            .buttonStyle(.bordered)
            Picker("View", selection: $model.calendarMode) {
                Text("Day").tag(CalendarViewMode.day)
                Text("Week").tag(CalendarViewMode.week)
                Text("Month").tag(CalendarViewMode.month)
                Text("Year").tag(CalendarViewMode.year)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 240)
            Menu {
                Button("Event") { model.newActivity(kind: .event) }
                Button("Task") { model.newActivity(kind: .task) }
                Button("Deadline") { model.newActivity(kind: .deadline) }
                Button("Reminder") { model.newActivity(kind: .reminder) }
                Button("Alarm") { model.newActivity(kind: .alarm) }
                Button("All-day event") { model.newActivity(kind: .allDayEvent) }
            } label: {
                Image(systemName: "plus")
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("New activity")
            .accessibilityLabel("New activity")
        }
        .padding(.horizontal, ABBOSpacing.l)
        .padding(.vertical, ABBOSpacing.s)
    }

    private var title: String {
        let format = model.format
        let calendar = model.calendar
        switch model.calendarMode {
        case .day:
            return format.day(model.focusDate, style: "EEEE d MMMM yyyy")
        case .week:
            guard let week = calendar.dateInterval(of: .weekOfYear, for: model.focusDate) else { return "" }
            let last = week.end.addingTimeInterval(-1)
            return "\(format.day(week.start, style: "d MMM")) – \(format.day(last, style: "d MMM yyyy"))"
        case .month:
            return format.day(model.focusDate, style: "MMMM yyyy")
        case .year:
            return format.day(model.focusDate, style: "yyyy")
        }
    }
}

// MARK: - Day and week

struct DayView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let day = model.calendar.startOfDay(for: model.focusDate)
        VStack(spacing: 0) {
            if model.calendar.isDateInToday(day), !model.overdue.isEmpty {
                OverdueSection()
            }
            UntimedStrip(days: [day])
            HourGrid(days: [day])
        }
    }
}

struct WeekView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let days = weekDays
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                Color.clear.frame(width: HourGrid.labelWidth)
                ForEach(days, id: \.self) { day in
                    let today = model.calendar.isDateInToday(day)
                    Button {
                        model.focusDate = day
                        model.calendarMode = .day
                    } label: {
                        VStack(spacing: 2) {
                            Text(model.format.day(day, style: "EEE")).font(ABBOFont.caption).foregroundStyle(ABBOColor.secondaryText)
                            Text(model.format.day(day, style: "d"))
                                .font(ABBOFont.headline)
                                .foregroundStyle(today ? ABBOColor.primaryButtonText : ABBOColor.primaryText)
                                .frame(width: 28, height: 28)
                                .background(Circle().fill(today ? ABBOColor.primaryButton : .clear))
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.vertical, ABBOSpacing.xs)
            UntimedStrip(days: days)
            HourGrid(days: days)
        }
    }

    private var weekDays: [Date] {
        let calendar = model.calendar
        guard let week = calendar.dateInterval(of: .weekOfYear, for: model.focusDate) else { return [model.focusDate] }
        return (0..<7).compactMap { calendar.date(byAdding: .day, value: $0, to: week.start) }
    }
}

/// Tasks that are late, kept on their original date and shown separately (spec §37).
struct OverdueSection: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: ABBOSpacing.xs) {
            Text("Overdue").font(ABBOFont.headline).foregroundStyle(ABBOColor.error)
            ForEach(model.overdue, id: \.activity.id) { item in
                HStack(spacing: ABBOSpacing.s) {
                    CompletionToggle(activity: item.activity)
                    CategoryDot(color: model.color(for: item.activity), size: 8)
                    Text(item.activity.title)
                    Text(reason(item)).font(ABBOFont.caption).foregroundStyle(ABBOColor.secondaryText)
                    Spacer()
                    Button("Edit") { model.edit(activityID: item.activity.id) }
                        .buttonStyle(.borderless)
                }
                .font(ABBOFont.callout)
            }
        }
        .padding(.horizontal, ABBOSpacing.l)
        .padding(.vertical, ABBOSpacing.s)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ABBOColor.secondaryBackground)
    }

    private func reason(_ item: OverdueTask) -> String {
        let format = model.format
        switch item.reason {
        case .pastDeadline:
            return item.activity.dueDate.map { "deadline passed \(format.day($0, style: "d MMM")) \(format.time($0))" } ?? "deadline passed"
        case .notDoneOnPlannedDay:
            let planned = item.activity.day.map { format.day($0.startOfDay(in: model.preferences.timeZone), style: "d MMM") } ?? ""
            let due = item.activity.dueDate.map { ", due \(format.day($0, style: "d MMM"))" } ?? ""
            return "planned for \(planned), not done\(due)"
        }
    }
}

struct CompletionToggle: View {
    @Environment(AppModel.self) private var model
    let activity: Activity

    var body: some View {
        let done = activity.status == .completed
        Button { model.toggleCompleted(activity) } label: {
            Image(systemName: done ? "checkmark.circle.fill" : "circle")
        }
        .buttonStyle(.plain)
        .accessibilityLabel(done ? "Mark as not done" : "Mark as done")
    }
}

/// All-day events and tasks without a time, above the hour grid (spec §14, §36).
struct UntimedStrip: View {
    @Environment(AppModel.self) private var model
    let days: [Date]

    var body: some View {
        let perDay = days.map { items(on: $0) }
        if perDay.contains(where: { !$0.isEmpty }) {
            HStack(alignment: .top, spacing: 0) {
                Text("all-day")
                    .font(ABBOFont.caption)
                    .foregroundStyle(ABBOColor.secondaryText)
                    .frame(width: HourGrid.labelWidth, alignment: .trailing)
                    .padding(.trailing, 4)
                ForEach(days.indices, id: \.self) { index in
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(perDay[index]) { occurrence in
                            UntimedItem(occurrence: occurrence, showTime: days.count == 1)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                    .padding(.horizontal, 2)
                }
            }
            .padding(.vertical, ABBOSpacing.xs)
            .frame(maxHeight: 160)
            Divider()
        }
    }

    private func items(on day: Date) -> [Occurrence] {
        let calendar = model.calendar
        guard let window = calendar.dateInterval(of: .day, for: day) else { return [] }
        return model.occurrences(in: window).filter { $0.start == nil }
            .sorted { ($0.activity.kind == .allDayEvent ? 0 : 1, $0.activity.title) < ($1.activity.kind == .allDayEvent ? 0 : 1, $1.activity.title) }
    }
}

struct UntimedItem: View {
    @Environment(AppModel.self) private var model
    let occurrence: Occurrence
    var showTime = true

    var body: some View {
        let activity = occurrence.activity
        let color = model.color(for: activity)
        HStack(spacing: 4) {
            if activity.kind == .task || activity.kind == .deadline {
                CompletionToggle(activity: activity)
            }
            Text(activity.title)
                .strikethrough(activity.status == .completed)
                .lineLimit(1)
            if showTime, let due = activity.dueDate {
                Text("due \(model.format.time(due))").foregroundStyle(ABBOColor.secondaryText)
            }
            Spacer(minLength: 0)
        }
        .font(ABBOFont.caption)
        .padding(.horizontal, 6).padding(.vertical, 3)
        .background(RoundedRectangle(cornerRadius: 5).fill(color.opacity(activity.kind == .allDayEvent ? 0.25 : 0.1)))
        .overlay(alignment: .leading) { Rectangle().fill(color).frame(width: 3) }
        .clipShape(RoundedRectangle(cornerRadius: 5))
        .contentShape(Rectangle())
        .onTapGesture { model.edit(occurrence) }
        .contextMenu { OccurrenceMenu(occurrence: occurrence) }
        .draggable(activity.id.uuidString)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }
}

struct OccurrenceMenu: View {
    @Environment(AppModel.self) private var model
    let occurrence: Occurrence

    var body: some View {
        Button("Edit…") { model.edit(occurrence) }
        Button("Duplicate") { model.duplicate(occurrence) }
        if occurrence.activity.kind == .task || occurrence.activity.kind == .deadline {
            Button(occurrence.activity.status == .completed ? "Mark as not done" : "Mark as done") {
                model.toggleCompleted(occurrence.activity)
            }
        }
        Divider()
        if occurrence.activity.isRecurring {
            Button("Delete this occurrence", role: .destructive) { model.delete(occurrence, onlyThis: true) }
            Button("Delete the whole series", role: .destructive) { model.delete(occurrence, onlyThis: false) }
        } else {
            Button("Delete", role: .destructive) { model.delete(occurrence, onlyThis: false) }
        }
    }
}
