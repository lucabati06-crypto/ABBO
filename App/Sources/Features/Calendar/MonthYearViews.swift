import SwiftUI
import ABBOCore

/// Month grid (spec §17). Click a day to open it.
struct MonthView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let calendar = model.calendar
        let days = gridDays(calendar)
        let month = calendar.component(.month, from: model.focusDate)
        let window = DateInterval(start: days.first ?? model.focusDate, end: calendar.date(byAdding: .day, value: 1, to: days.last ?? model.focusDate) ?? model.focusDate)
        let all = model.occurrences(in: window)
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                ForEach(0..<7, id: \.self) { index in
                    Text(weekdaySymbol(index, calendar)).font(ABBOFont.caption).foregroundStyle(ABBOColor.secondaryText)
                        .frame(maxWidth: .infinity)
                }
            }
            .padding(.vertical, ABBOSpacing.xs)
            let rows = days.count / 7
            VStack(spacing: 0) {
                ForEach(0..<rows, id: \.self) { row in
                    HStack(spacing: 0) {
                        ForEach(0..<7, id: \.self) { column in
                            let day = days[row * 7 + column]
                            MonthCell(day: day, inMonth: calendar.component(.month, from: day) == month,
                                      items: items(on: day, from: all, calendar))
                        }
                    }
                    .frame(maxHeight: .infinity)
                }
            }
        }
    }

    private func items(on day: Date, from all: [Occurrence], _ calendar: Calendar) -> [Occurrence] {
        let start = calendar.startOfDay(for: day)
        let end = calendar.date(byAdding: .day, value: 1, to: start) ?? start
        let zone = model.preferences.timeZone
        return all.filter { occurrence in
            if let s = occurrence.start {
                let e = max(occurrence.end ?? s, s)
                return s < end && (e > start || s >= start)
            }
            guard let first = occurrence.activity.day else { return false }
            let last = occurrence.activity.endDay ?? first
            let today = LocalDate(start, in: zone)
            return first <= today && today <= last
        }
        .sorted { ($0.start ?? .distantPast) < ($1.start ?? .distantPast) }
    }

    private func gridDays(_ calendar: Calendar) -> [Date] {
        guard let month = calendar.dateInterval(of: .month, for: model.focusDate),
              let firstWeek = calendar.dateInterval(of: .weekOfYear, for: month.start) else { return [] }
        let lastDay = month.end.addingTimeInterval(-1)
        guard let lastWeek = calendar.dateInterval(of: .weekOfYear, for: lastDay) else { return [] }
        var days: [Date] = []
        var cursor = firstWeek.start
        while cursor < lastWeek.end {
            days.append(cursor)
            cursor = calendar.date(byAdding: .day, value: 1, to: cursor) ?? lastWeek.end
        }
        return days
    }
}

func weekdaySymbol(_ index: Int, _ calendar: Calendar) -> String {
    let symbols = calendar.shortWeekdaySymbols
    return symbols[(calendar.firstWeekday - 1 + index) % 7]
}

private struct MonthCell: View {
    @Environment(AppModel.self) private var model
    let day: Date
    let inMonth: Bool
    let items: [Occurrence]

    var body: some View {
        let today = model.calendar.isDateInToday(day)
        VStack(alignment: .leading, spacing: 2) {
            Text("\(model.calendar.component(.day, from: day))")
                .font(ABBOFont.callout.weight(today ? .bold : .regular))
                .foregroundStyle(today ? ABBOColor.primaryButtonText : (inMonth ? ABBOColor.primaryText : ABBOColor.secondaryText))
                .frame(width: 24, height: 24)
                .background(Circle().fill(today ? ABBOColor.primaryButton : .clear))
            ForEach(items.prefix(3)) { occurrence in
                HStack(spacing: 3) {
                    CategoryDot(color: model.color(for: occurrence.activity), size: 6)
                    if let start = occurrence.start {
                        Text(model.format.time(start)).foregroundStyle(ABBOColor.secondaryText)
                    }
                    Text(occurrence.activity.title).lineLimit(1)
                        .strikethrough(occurrence.activity.status == .completed)
                }
                .font(.system(size: 10))
                .onTapGesture { model.edit(occurrence) }
            }
            if items.count > 3 {
                Text("+\(items.count - 3) more").font(.system(size: 10)).foregroundStyle(ABBOColor.secondaryText)
            }
            Spacer(minLength: 0)
        }
        .padding(4)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .overlay(Rectangle().stroke(ABBOColor.border, lineWidth: 0.5))
        .contentShape(Rectangle())
        .onTapGesture(count: 2) {
            model.focusDate = day
            model.newActivity(kind: .event)
        }
        .onTapGesture {
            model.focusDate = day
            model.calendarMode = .day
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(model.format.day(day)), \(items.count) items")
        .accessibilityAddTraits(.isButton)
    }
}

/// Year overview with twelve small months (spec §18). Days with activities show a dot.
struct YearView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let calendar = model.calendar
        let year = calendar.dateInterval(of: .year, for: model.focusDate) ?? DateInterval(start: model.focusDate, duration: 86_400 * 365)
        let busy = busyDays(in: year, calendar)
        ScrollView {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: ABBOSpacing.l), count: 4), spacing: ABBOSpacing.l) {
                ForEach(0..<12, id: \.self) { offset in
                    if let month = calendar.date(byAdding: .month, value: offset, to: year.start) {
                        MiniMonth(month: month, busy: busy)
                    }
                }
            }
            .padding(ABBOSpacing.l)
        }
    }

    private func busyDays(in year: DateInterval, _ calendar: Calendar) -> [Date: Color] {
        var result: [Date: Color] = [:]
        for occurrence in model.occurrences(in: year) {
            let date = occurrence.start ?? occurrence.activity.day?.startOfDay(in: model.preferences.timeZone)
            guard let date else { continue }
            let key = calendar.startOfDay(for: date)
            if result[key] == nil { result[key] = model.color(for: occurrence.activity) }
        }
        return result
    }
}

private struct MiniMonth: View {
    @Environment(AppModel.self) private var model
    let month: Date
    let busy: [Date: Color]

    var body: some View {
        let calendar = model.calendar
        VStack(alignment: .leading, spacing: 4) {
            Button(model.format.day(month, style: "MMMM")) {
                model.focusDate = month
                model.calendarMode = .month
            }
            .buttonStyle(.plain)
            .font(ABBOFont.headline)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 0), count: 7), spacing: 2) {
                ForEach(0..<7, id: \.self) { index in
                    Text(String(weekdaySymbol(index, calendar).prefix(1))).font(.system(size: 9)).foregroundStyle(ABBOColor.secondaryText)
                }
                ForEach(Array(cells(calendar).enumerated()), id: \.offset) { _, day in
                    if let day {
                        let today = calendar.isDateInToday(day)
                        VStack(spacing: 1) {
                            Text("\(calendar.component(.day, from: day))")
                                .font(.system(size: 10, weight: today ? .bold : .regular))
                                .foregroundStyle(today ? ABBOColor.primaryButtonText : ABBOColor.primaryText)
                                .frame(width: 18, height: 18)
                                .background(Circle().fill(today ? ABBOColor.primaryButton : .clear))
                            Circle().fill(busy[calendar.startOfDay(for: day)] ?? .clear).frame(width: 4, height: 4)
                        }
                        .contentShape(Rectangle())
                        .onTapGesture {
                            model.focusDate = day
                            model.calendarMode = .day
                        }
                    } else {
                        Color.clear.frame(height: 23)
                    }
                }
            }
        }
    }

    private func cells(_ calendar: Calendar) -> [Date?] {
        guard let interval = calendar.dateInterval(of: .month, for: month) else { return [] }
        let weekday = calendar.component(.weekday, from: interval.start)
        let leading = (weekday - calendar.firstWeekday + 7) % 7
        var cells: [Date?] = Array(repeating: nil, count: leading)
        var cursor = interval.start
        while cursor < interval.end {
            cells.append(cursor)
            cursor = calendar.date(byAdding: .day, value: 1, to: cursor) ?? interval.end
        }
        return cells
    }
}
