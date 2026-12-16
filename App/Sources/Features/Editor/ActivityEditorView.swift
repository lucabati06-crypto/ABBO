import SwiftUI
import ABBOCore

/// Full editor for any activity (spec §16, §19, §34, §39). Nothing is saved until Save.
struct ActivityEditorView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let request: EditorRequest

    @State private var activity: Activity
    @State private var dayDate = Date()
    @State private var endDayDate = Date()
    @State private var hasDay = true
    @State private var hasTimeSlot = false
    @State private var hasDueDate = false
    @State private var dueDate = Date()
    @State private var start = Date()
    @State private var end = Date()
    @State private var repeats = false
    @State private var rule = RecurrenceRule(frequency: .weekly)
    @State private var repeatEnd = RepeatEnd.never
    @State private var untilDate = Date()
    @State private var count = 10
    @State private var alertChoice = AlertChoice.inherit
    @State private var alertRules: [AlertRule] = []
    @State private var confirmDelete = false

    enum RepeatEnd: Hashable { case never, until, count }
    enum AlertChoice: Hashable { case inherit, custom, none }

    init(request: EditorRequest) {
        self.request = request
        _activity = State(initialValue: request.activity)
    }

    private var zone: TimeZone { activity.timeZone }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    TextField("Title", text: $activity.title, prompt: Text("What is it?"))
                        .font(ABBOFont.headline)
                    Picker("Type", selection: $activity.kind) {
                        Text("Event").tag(ActivityKind.event)
                        Text("Task").tag(ActivityKind.task)
                        Text("Deadline").tag(ActivityKind.deadline)
                        Text("Reminder").tag(ActivityKind.reminder)
                        Text("Alarm").tag(ActivityKind.alarm)
                        Text("All-day event").tag(ActivityKind.allDayEvent)
                    }
                    Picker("Category", selection: $activity.categoryID) {
                        Text("None").tag(UUID?.none)
                        ForEach(model.categories, id: \.id) { category in
                            Label {
                                Text(category.name)
                            } icon: {
                                Image(systemName: "circle.fill").foregroundStyle(Color(hex: category.colorHex))
                            }
                            .tag(Optional(category.id))
                        }
                    }
                }
                Section("When") { whenSection }
                if activity.kind != .allDayEvent {
                    Section("Time zone") { zoneSection }
                }
                Section("Repeat") { repeatSection }
                Section("Alerts") { alertSection }
                Section("Details") {
                    TextField("Location", text: optional(\.location))
                    TextField("Description", text: optional(\.details), axis: .vertical).lineLimit(2...5)
                    TextField("Notes", text: optional(\.notes), axis: .vertical).lineLimit(2...5)
                    if !activity.attachmentIDs.isEmpty {
                        ForEach(activity.attachmentIDs, id: \.self) { id in
                            if let attachment = model.attachment(id) { AttachmentChip(attachment: attachment) }
                        }
                    }
                }
                if !request.isNew {
                    Section {
                        LabeledContent("Source", value: sourceLabel)
                        LabeledContent("Last changed", value: "\(model.format.day(activity.updatedAt, style: "d MMM yyyy")) \(model.format.time(activity.updatedAt))")
                    }
                    .font(ABBOFont.caption)
                }
            }
            .formStyle(.grouped)

            Divider()
            HStack {
                if !request.isNew {
                    Button("Delete…", role: .destructive) { confirmDelete = true }
                    Button("Duplicate") {
                        if let occurrence = currentOccurrence { model.duplicate(occurrence) }
                        dismiss()
                    }
                    if activity.kind == .task || activity.kind == .deadline {
                        Button(activity.status == .completed ? "Mark as not done" : "Mark as done") {
                            model.toggleCompleted(activity)
                            dismiss()
                        }
                    }
                }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") { save() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(activity.title.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            .padding(ABBOSpacing.m)
        }
        .frame(width: 520, height: 680)
        .onAppear(perform: load)
        .confirmationDialog("Delete \"\(activity.title)\"?", isPresented: $confirmDelete) {
            if request.activity.isRecurring, request.occurrenceStart != nil {
                Button("Delete only this occurrence", role: .destructive) { delete(onlyThis: true) }
                Button("Delete the whole series", role: .destructive) { delete(onlyThis: false) }
            } else {
                Button("Delete", role: .destructive) { delete(onlyThis: false) }
            }
        } message: {
            Text("You can undo this from History.")
        }
    }

    // MARK: Sections

    @ViewBuilder
    private var whenSection: some View {
        switch activity.kind {
        case .event:
            DatePicker("Starts", selection: $start)
            DatePicker("Ends", selection: $end, in: start...)
            durationShortcuts
        case .reminder, .alarm:
            DatePicker("At", selection: $start)
            if activity.kind == .alarm {
                Text("On the Mac an alarm is a notification with sound. Alarms that ring through silent mode need the iPhone version.")
                    .font(ABBOFont.caption).foregroundStyle(ABBOColor.secondaryText)
            }
        case .allDayEvent:
            DatePicker("From", selection: $dayDate, displayedComponents: .date)
            DatePicker("To", selection: $endDayDate, in: dayDate..., displayedComponents: .date)
        case .task:
            Toggle("Give it a time slot", isOn: $hasTimeSlot)
            if hasTimeSlot {
                DatePicker("Starts", selection: $start)
                DatePicker("Ends", selection: $end, in: start...)
            } else {
                Toggle("Planned for a day", isOn: $hasDay)
                if hasDay { DatePicker("Day", selection: $dayDate, displayedComponents: .date) }
            }
            Toggle("Has a deadline", isOn: $hasDueDate)
            if hasDueDate { DatePicker("Due", selection: $dueDate) }
        case .deadline:
            DatePicker("Due", selection: $dueDate)
        }
    }

    private var durationShortcuts: some View {
        HStack {
            Text("Duration").foregroundStyle(ABBOColor.secondaryText)
            ForEach([30, 60, 90, 120], id: \.self) { minutes in
                Button(minutes < 60 ? "\(minutes) min" : minutes % 60 == 0 ? "\(minutes / 60) h" : "1 h 30") {
                    end = start.addingTimeInterval(TimeInterval(minutes * 60))
                }
                .buttonStyle(SecondaryButtonStyle())
            }
        }
    }

    @ViewBuilder
    private var zoneSection: some View {
        Picker("Time zone", selection: $activity.timeZoneID) {
            ForEach(TimeZone.knownTimeZoneIdentifiers, id: \.self) { Text($0).tag($0) }
        }
        Picker("When I travel", selection: $activity.anchor) {
            Text("Keep the real moment (fixed time zone)").tag(TimeAnchor.fixedZone)
            Text("Keep the local clock time").tag(TimeAnchor.floating)
        }
        if activity.timeZoneID != model.preferences.timeZoneID, activity.kind != .task || hasTimeSlot {
            let format = model.format
            Text("\(format.time(start, in: zone)) in \(zone.identifier) is \(format.time(start)) for you (\(model.preferences.timeZoneID)).")
                .font(ABBOFont.caption).foregroundStyle(ABBOColor.secondaryText)
        }
    }

    @ViewBuilder
    private var repeatSection: some View {
        Toggle("Repeats", isOn: $repeats)
        if repeats {
            Picker("Every", selection: $rule.frequency) {
                Text("Day").tag(RecurrenceRule.Frequency.daily)
                Text("Week").tag(RecurrenceRule.Frequency.weekly)
                Text("Month").tag(RecurrenceRule.Frequency.monthly)
                Text("Year").tag(RecurrenceRule.Frequency.yearly)
            }
            Stepper("Interval: every \(rule.interval)", value: $rule.interval, in: 1...52)
            if rule.frequency == .weekly {
                HStack(spacing: 4) {
                    ForEach(0..<7, id: \.self) { index in
                        let weekday = (model.calendar.firstWeekday - 1 + index) % 7 + 1
                        let on = rule.weekdays.contains(weekday)
                        Button(weekdaySymbol(index, model.calendar)) {
                            if on { rule.weekdays.remove(weekday) } else { rule.weekdays.insert(weekday) }
                        }
                        .buttonStyle(.plain)
                        .font(ABBOFont.caption)
                        .frame(width: 36, height: 26)
                        .foregroundStyle(on ? ABBOColor.primaryButtonText : ABBOColor.primaryText)
                        .background(RoundedRectangle(cornerRadius: 6).fill(on ? ABBOColor.primaryButton : ABBOColor.secondaryBackground))
                        .accessibilityAddTraits(on ? .isSelected : [])
                    }
                }
            }
            Picker("Ends", selection: $repeatEnd) {
                Text("Never").tag(RepeatEnd.never)
                Text("On a date").tag(RepeatEnd.until)
                Text("After a number of times").tag(RepeatEnd.count)
            }
            if repeatEnd == .until { DatePicker("Last day", selection: $untilDate, displayedComponents: .date) }
            if repeatEnd == .count { Stepper("\(count) times", value: $count, in: 1...999) }
            if !rule.pauses.isEmpty {
                ForEach(rule.pauses.indices, id: \.self) { index in
                    let pause = rule.pauses[index]
                    HStack {
                        Text("Paused \(pause.name.map { "(\($0)) " } ?? "")\(model.format.day(pause.interval.start, style: "d MMM")) – \(model.format.day(pause.interval.end, style: "d MMM"))")
                        Spacer()
                        Button("Remove") { rule.pauses.remove(at: index) }.buttonStyle(.borderless)
                    }
                    .font(ABBOFont.caption)
                }
            }
            if request.occurrenceStart != nil {
                Text("Changes here apply to the whole series. To change only one day, drag that occurrence in the calendar or delete only that occurrence.")
                    .font(ABBOFont.caption).foregroundStyle(ABBOColor.secondaryText)
            }
        }
    }

    @ViewBuilder
    private var alertSection: some View {
        Picker("Alerts", selection: $alertChoice) {
            Text("Use category or general settings").tag(AlertChoice.inherit)
            Text("Custom for this item").tag(AlertChoice.custom)
            Text("No alerts").tag(AlertChoice.none)
        }
        if alertChoice == .custom {
            AlertRulesEditor(rules: $alertRules)
        }
    }

    private var sourceLabel: String {
        switch activity.source {
        case .manual: return "Added by you"
        case .assistant: return "Added from chat"
        case .canvas: return "Canvas"
        case .fileImport: return "Imported from a file"
        case .sync: return "Sync"
        }
    }

    private func optional(_ keyPath: WritableKeyPath<Activity, String?>) -> Binding<String> {
        Binding(get: { activity[keyPath: keyPath] ?? "" },
                set: { activity[keyPath: keyPath] = $0.isEmpty ? nil : $0 })
    }

    private var currentOccurrence: Occurrence? {
        let original = request.activity
        return Occurrence(activity: original, originalStart: request.occurrenceStart ?? original.start,
                          start: request.occurrenceStart ?? original.start, end: original.end, isRescheduledException: false)
    }

    // MARK: Load and save

    private func load() {
        let a = request.activity
        let now = Date()
        start = a.start ?? model.calendar.date(bySettingHour: 9, minute: 0, second: 0, of: model.focusDate) ?? now
        end = a.end ?? start.addingTimeInterval(3600)
        dayDate = a.day?.startOfDay(in: zone) ?? a.start ?? model.focusDate
        endDayDate = a.endDay?.startOfDay(in: zone) ?? dayDate
        hasDay = a.day != nil || a.start == nil
        hasTimeSlot = a.kind == .task && a.start != nil
        hasDueDate = a.dueDate != nil
        dueDate = a.dueDate ?? model.calendar.date(bySettingHour: 23, minute: 59, second: 0, of: model.focusDate) ?? now
        if let recurrence = a.recurrence {
            repeats = true
            rule = recurrence
            repeatEnd = recurrence.until != nil ? .until : recurrence.count != nil ? .count : .never
            untilDate = recurrence.until ?? now
            count = recurrence.count ?? 10
        }
        switch a.alerts {
        case nil: alertChoice = .inherit
        case .some(let override) where override.rules.isEmpty: alertChoice = .none
        case .some(let override): alertChoice = .custom; alertRules = override.rules
        }
        if alertRules.isEmpty { alertRules = model.preferences.defaultAlerts }
    }

    private func save() {
        var a = activity
        a.title = a.title.trimmingCharacters(in: .whitespaces)
        a.start = nil; a.end = nil; a.day = nil; a.endDay = nil
        a.dueDate = nil
        switch a.kind {
        case .event:
            a.start = start; a.end = max(end, start)
        case .reminder, .alarm:
            a.start = start
        case .allDayEvent:
            a.day = LocalDate(dayDate, in: zone)
            let last = LocalDate(endDayDate, in: zone)
            a.endDay = last > a.day! ? last : nil
        case .task:
            if hasTimeSlot {
                a.start = start; a.end = max(end, start)
            } else if hasDay {
                a.day = LocalDate(dayDate, in: zone)
            } else if hasDueDate {
                a.day = LocalDate(dueDate, in: zone)
            } else {
                a.day = LocalDate(Date(), in: zone)
            }
            if hasDueDate { a.dueDate = dueDate }
        case .deadline:
            a.dueDate = dueDate
            a.day = LocalDate(dueDate, in: zone)
        }
        if repeats {
            var r = rule
            r.until = repeatEnd == .until ? model.calendar.date(bySettingHour: 23, minute: 59, second: 59, of: untilDate) : nil
            r.count = repeatEnd == .count ? count : nil
            if r.frequency != .weekly { r.weekdays = [] }
            a.recurrence = r
        } else {
            a.recurrence = nil
        }
        switch alertChoice {
        case .inherit: a.alerts = nil
        case .none: a.alerts = .noAlerts
        case .custom: a.alerts = AlertOverride(rules: alertRules)
        }
        model.save(a, isNew: request.isNew)
        dismiss()
    }

    private func delete(onlyThis: Bool) {
        if let occurrence = currentOccurrence { model.delete(occurrence, onlyThis: onlyThis) }
        dismiss()
    }
}

/// List of alert rules: when and how (spec §39).
struct AlertRulesEditor: View {
    @Binding var rules: [AlertRule]
    static let offsets = [0, 5, 10, 15, 30, 60, 120, 1440]

    var body: some View {
        VStack(alignment: .leading, spacing: ABBOSpacing.xs) {
            ForEach(rules.indices, id: \.self) { index in
                HStack {
                    Picker("When", selection: minutesBinding(index)) {
                        ForEach(Self.offsets, id: \.self) { Text(Self.label($0)).tag($0) }
                    }
                    .labelsHidden()
                    Picker("How", selection: $rules[index].mode) {
                        Text("Sound").tag(AlertMode.sound)
                        Text("Alarm").tag(AlertMode.persistentAlarm)
                        Text("Silent").tag(AlertMode.silent)
                        Text("Vibration").tag(AlertMode.vibration)
                        Text("Off").tag(AlertMode.disabled)
                    }
                    .labelsHidden()
                    Button { rules.remove(at: index) } label: { Image(systemName: "minus.circle") }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Remove alert")
                }
            }
            Button("Add alert") { rules.append(.standard) }.buttonStyle(.borderless)
        }
    }

    static func label(_ minutes: Int) -> String {
        switch minutes {
        case 0: return "At the time"
        case 1440: return "1 day before"
        case let m where m >= 60: return "\(m / 60) h before"
        default: return "\(minutes) min before"
        }
    }

    private func minutesBinding(_ index: Int) -> Binding<Int> {
        Binding(get: {
            if case .minutesBefore(let m) = rules[index].trigger { return m }
            return 0
        }, set: { rules[index].trigger = .minutesBefore($0) })
    }
}
