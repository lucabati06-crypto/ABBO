import SwiftUI
import ABBOCore

/// 24-hour grid for one or more days. Double-click an empty slot to add, drag a block to move it,
/// drag its bottom edge to change the duration. Changes snap to 15 minutes (spec §14, §16).
struct HourGrid: View {
    @Environment(AppModel.self) private var model
    let days: [Date]
    static let labelWidth: CGFloat = 52
    static let hourHeight: CGFloat = 56

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                HStack(alignment: .top, spacing: 0) {
                    VStack(spacing: 0) {
                        ForEach(0..<24, id: \.self) { hour in
                            Text(hourLabel(hour))
                                .font(ABBOFont.caption)
                                .foregroundStyle(ABBOColor.secondaryText)
                                .frame(width: Self.labelWidth - 6, height: Self.hourHeight, alignment: .topTrailing)
                                .offset(y: -7)
                                .id(hour)
                        }
                    }
                    .frame(width: Self.labelWidth, alignment: .leading)
                    GeometryReader { geo in
                        let width = geo.size.width / CGFloat(max(days.count, 1))
                        HStack(spacing: 0) {
                            ForEach(days.indices, id: \.self) { index in
                                DayColumn(day: days[index], dayIndex: index, columnWidth: width, dayCount: days.count)
                                    .frame(width: width)
                            }
                        }
                    }
                }
                .frame(height: Self.hourHeight * 24)
                .padding(.top, 8)
            }
            .onAppear {
                let hour = max(0, min(23, model.calendar.component(.hour, from: Date()) - 1))
                proxy.scrollTo(min(hour, 7), anchor: .top)
            }
        }
    }

    private func hourLabel(_ hour: Int) -> String {
        guard hour > 0 else { return "" }
        if model.preferences.uses24HourClock { return String(format: "%02d:00", hour) }
        let h = hour % 12 == 0 ? 12 : hour % 12
        return "\(h) \(hour < 12 ? "AM" : "PM")"
    }
}

private struct PlacedOccurrence: Identifiable {
    var occurrence: Occurrence
    var top: CGFloat
    var height: CGFloat
    var column: Int
    var columns: Int
    var id: String { occurrence.id }
}

private struct DayColumn: View {
    @Environment(AppModel.self) private var model
    let day: Date
    let dayIndex: Int
    let columnWidth: CGFloat
    let dayCount: Int

    var body: some View {
        let calendar = model.calendar
        let dayStart = calendar.startOfDay(for: day)
        let dayEnd = calendar.date(byAdding: .day, value: 1, to: dayStart) ?? dayStart.addingTimeInterval(86_400)
        let placed = layout(model.occurrences(in: DateInterval(start: dayStart, end: dayEnd)).filter { $0.start != nil },
                            dayStart: dayStart, dayEnd: dayEnd)
        ZStack(alignment: .topLeading) {
            VStack(spacing: 0) {
                ForEach(0..<24, id: \.self) { _ in
                    VStack(spacing: 0) {
                        Divider()
                        Spacer(minLength: 0)
                    }
                    .frame(height: HourGrid.hourHeight)
                }
            }
            .overlay(alignment: .leading) { Divider() }
            .contentShape(Rectangle())
            .onTapGesture(count: 2) { location in
                let minutes = Int(location.y / HourGrid.hourHeight * 60) / 15 * 15
                let start = calendar.date(byAdding: .minute, value: minutes, to: dayStart) ?? dayStart
                model.newActivity(kind: .event, start: start)
            }
            .dropDestination(for: String.self) { items, location in
                guard let id = items.first.flatMap(UUID.init(uuidString:)), let activity = model.store.activity(id: id),
                      activity.start == nil else { return false }
                let minutes = Int(location.y / HourGrid.hourHeight * 60) / 15 * 15
                let start = calendar.date(byAdding: .minute, value: minutes, to: dayStart) ?? dayStart
                model.schedule(activity, at: start)
                return true
            }
            .accessibilityLabel("Empty time on \(model.format.day(day))")
            .accessibilityHint("Double-click to add an event")

            ForEach(placed) { item in
                let width = (columnWidth - 6) / CGFloat(item.columns)
                EventBlock(occurrence: item.occurrence, height: item.height, columnWidth: columnWidth, dayIndex: dayIndex, dayCount: dayCount)
                    .frame(width: width - 2, height: item.height)
                    .offset(x: 3 + CGFloat(item.column) * width, y: item.top)
            }

            if calendar.isDate(model.now, inSameDayAs: day) {
                let y = CGFloat(model.now.timeIntervalSince(dayStart) / 3600) * HourGrid.hourHeight
                HStack(spacing: 0) {
                    Circle().fill(ABBOColor.error).frame(width: 8, height: 8)
                    Rectangle().fill(ABBOColor.error).frame(height: 1.5)
                }
                .offset(x: -4, y: y - 4)
                .allowsHitTesting(false)
                .accessibilityLabel("Now")
            }
        }
    }

    /// Side-by-side columns for overlapping items.
    private func layout(_ occurrences: [Occurrence], dayStart: Date, dayEnd: Date) -> [PlacedOccurrence] {
        let sorted = occurrences.sorted { ($0.start ?? .distantPast) < ($1.start ?? .distantPast) }
        var result: [PlacedOccurrence] = []
        var cluster: [Int] = []
        var columnEnds: [Date] = []
        var clusterEnd = Date.distantPast

        func closeCluster() {
            for index in cluster { result[index].columns = max(columnEnds.count, 1) }
            cluster = []
            columnEnds = []
        }

        for occurrence in sorted {
            guard let start = occurrence.start else { continue }
            let end = max(occurrence.end ?? start, start.addingTimeInterval(15 * 60))
            if start >= clusterEnd { closeCluster() }
            let column = columnEnds.firstIndex { $0 <= start } ?? columnEnds.count
            if column == columnEnds.count { columnEnds.append(end) } else { columnEnds[column] = end }
            clusterEnd = max(clusterEnd, end)
            let visibleStart = max(start, dayStart)
            let visibleEnd = min(end, dayEnd)
            let top = CGFloat(visibleStart.timeIntervalSince(dayStart) / 3600) * HourGrid.hourHeight
            let height = max(18, CGFloat(visibleEnd.timeIntervalSince(visibleStart) / 3600) * HourGrid.hourHeight)
            result.append(PlacedOccurrence(occurrence: occurrence, top: top, height: height, column: column, columns: 1))
            cluster.append(result.count - 1)
        }
        closeCluster()
        return result
    }
}

private struct EventBlock: View {
    @Environment(AppModel.self) private var model
    let occurrence: Occurrence
    let height: CGFloat
    let columnWidth: CGFloat
    let dayIndex: Int
    let dayCount: Int
    @State private var drag: CGSize = .zero
    @State private var resize: CGFloat = 0

    private var stepHeight: CGFloat { HourGrid.hourHeight / 4 }

    var body: some View {
        let activity = occurrence.activity
        let color = model.color(for: activity)
        let pointInTime = occurrence.end == nil || occurrence.end == occurrence.start
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 3) {
                if activity.kind == .alarm { Image(systemName: "alarm") }
                if activity.kind == .reminder { Image(systemName: "bell") }
                if activity.isRecurring { Image(systemName: "repeat").font(.system(size: 8)) }
                Text(activity.title).font(.system(size: 11, weight: .semibold)).lineLimit(height > 36 ? 2 : 1)
                    .strikethrough(activity.status == .completed)
            }
            if height > 34 {
                Text(model.format.range(occurrence.start, pointInTime ? nil : occurrence.end))
                    .font(.system(size: 10))
                    .foregroundStyle(ABBOColor.secondaryText)
            }
            if height > 52, let location = activity.location, !location.isEmpty {
                Text(location).font(.system(size: 10)).foregroundStyle(ABBOColor.secondaryText).lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 5)
        .padding(.vertical, 3)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .frame(height: max(18, height + resize), alignment: .top)
        .background(RoundedRectangle(cornerRadius: 5).fill(color.opacity(activity.status == .cancelled ? 0.08 : 0.22)))
        .overlay(alignment: .leading) { Rectangle().fill(color).frame(width: 3) }
        .clipShape(RoundedRectangle(cornerRadius: 5))
        .overlay(alignment: .bottom) {
            if !pointInTime {
                Rectangle().fill(Color.clear).frame(height: 6).contentShape(Rectangle())
                    .onHover { inside in if inside { NSCursor.resizeUpDown.push() } else { NSCursor.pop() } }
                    .gesture(DragGesture(minimumDistance: 2)
                        .onChanged { resize = ($0.translation.height / stepHeight).rounded() * stepHeight }
                        .onEnded { _ in commitResize() })
            }
        }
        .offset(drag)
        .opacity(drag == .zero ? 1 : 0.8)
        .zIndex(drag == .zero ? 0 : 10)
        .contentShape(Rectangle())
        .onTapGesture { model.edit(occurrence) }
        .gesture(DragGesture(minimumDistance: 4)
            .onChanged { value in
                let dy = (value.translation.height / stepHeight).rounded() * stepHeight
                let dx = dayCount > 1 ? (value.translation.width / columnWidth).rounded() * columnWidth : 0
                drag = CGSize(width: dx, height: dy)
            }
            .onEnded { _ in commitMove() })
        .contextMenu { OccurrenceMenu(occurrence: occurrence) }
        .help(activity.title)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityHint("Opens the editor. Drag to move.")
    }

    private func commitMove() {
        defer { drag = .zero }
        guard let start = occurrence.start else { return }
        let minutes = Int((drag.height / stepHeight).rounded()) * 15
        let days = dayCount > 1 ? Int((drag.width / columnWidth).rounded()) : 0
        guard minutes != 0 || days != 0 else { return }
        let calendar = model.calendar
        let shift: (Date) -> Date = { date in
            let moved = calendar.date(byAdding: .day, value: days, to: date) ?? date
            return moved.addingTimeInterval(TimeInterval(minutes * 60))
        }
        model.move(occurrence, to: shift(start), end: occurrence.end.map(shift))
    }

    private func commitResize() {
        defer { resize = 0 }
        guard let start = occurrence.start, let end = occurrence.end else { return }
        let minutes = Int((resize / stepHeight).rounded()) * 15
        guard minutes != 0 else { return }
        let newEnd = max(start.addingTimeInterval(15 * 60), end.addingTimeInterval(TimeInterval(minutes * 60)))
        model.move(occurrence, to: start, end: newEnd)
    }
}
