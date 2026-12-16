import SwiftUI
import ABBOCore

/// Editable preview before anything from a file is saved (spec §45, §46). Nothing is added until Confirm.
struct ImportPreviewView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State var proposal: ImportProposal

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: ABBOSpacing.xs) {
                Text("Review before adding").font(ABBOFont.title)
                Text("\(proposal.candidates.count) items found. Untick anything you don't want, or edit titles and times. Items marked with a warning need a look.")
                    .font(ABBOFont.callout).foregroundStyle(ABBOColor.secondaryText)
            }
            .padding(ABBOSpacing.l)
            Divider()
            List {
                ForEach($proposal.candidates) { $candidate in
                    CandidateRow(candidate: $candidate)
                }
                if !proposal.unrecognized.isEmpty {
                    Section("Not understood (not imported)") {
                        ForEach(proposal.unrecognized, id: \.self) { Text($0).font(ABBOFont.caption) }
                    }
                }
            }
            Divider()
            HStack {
                Button("Select all") { setAll(true) }
                Button("Select none") { setAll(false) }
                Spacer()
                Button("Cancel") { model.importProposal = nil; dismiss() }.keyboardShortcut(.cancelAction)
                Button("Add \(includedCount) items") {
                    model.commitImport(proposal)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(includedCount == 0)
            }
            .padding(ABBOSpacing.m)
        }
        .frame(width: 640, height: 620)
    }

    private var includedCount: Int { proposal.candidates.filter(\.include).count }

    private func setAll(_ on: Bool) {
        for index in proposal.candidates.indices { proposal.candidates[index].include = on }
    }
}

private struct CandidateRow: View {
    @Environment(AppModel.self) private var model
    @Binding var candidate: ImportCandidate

    var body: some View {
        HStack(alignment: .top, spacing: ABBOSpacing.s) {
            Toggle("", isOn: $candidate.include).labelsHidden()
            VStack(alignment: .leading, spacing: 4) {
                TextField("Title", text: $candidate.activity.title).textFieldStyle(.plain).font(ABBOFont.headline)
                HStack {
                    if candidate.activity.start != nil {
                        DatePicker("Start", selection: Binding(get: { candidate.activity.start ?? Date() }, set: { new in
                            let duration = candidate.activity.duration ?? 0
                            candidate.activity.start = new
                            if candidate.activity.end != nil { candidate.activity.end = new.addingTimeInterval(duration) }
                        }))
                        .labelsHidden()
                        .environment(\.timeZone, candidate.activity.timeZone)
                        if candidate.activity.end != nil {
                            Text("–")
                            DatePicker("End", selection: Binding(get: { candidate.activity.end ?? Date() }, set: { new in
                                if let start = candidate.activity.start, new > start { candidate.activity.end = new }
                            }), displayedComponents: .hourAndMinute)
                            .labelsHidden()
                            .environment(\.timeZone, candidate.activity.timeZone)
                        }
                    } else if let day = candidate.activity.day {
                        Text(model.format.day(day.startOfDay(in: model.preferences.timeZone))).font(ABBOFont.callout)
                    }
                    if let due = candidate.activity.dueDate {
                        Text("due \(model.format.day(due, style: "d MMM")) \(model.format.time(due))").font(ABBOFont.callout)
                    }
                    Picker("Category", selection: $candidate.activity.categoryID) {
                        Text("No category").tag(UUID?.none)
                        ForEach(model.categories, id: \.id) { Text($0.name).tag(Optional($0.id)) }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 160)
                }
                if let rule = candidate.activity.recurrence {
                    Text(repeatText(rule)).font(ABBOFont.caption).foregroundStyle(ABBOColor.secondaryText)
                }
                if candidate.isDuplicate { flag("Looks like something already in your calendar", "doc.on.doc") }
                if !candidate.conflicts.isEmpty { flag("Overlaps: \(candidate.conflicts.joined(separator: ", "))", "exclamationmark.triangle") }
                if let problem = candidate.problem { flag(problem, "xmark.octagon") }
                if candidate.uncertain { flag(candidate.note ?? "Not sure this was read correctly", "questionmark.circle") }
                else if let note = candidate.note { Text(note).font(ABBOFont.caption).foregroundStyle(ABBOColor.secondaryText) }
            }
        }
        .opacity(candidate.include ? 1 : 0.5)
        .padding(.vertical, 4)
    }

    private func repeatText(_ rule: RecurrenceRule) -> String {
        let symbols = model.calendar.shortWeekdaySymbols
        let days = rule.weekdays.sorted { (($0 + 5) % 7) < (($1 + 5) % 7) }.map { symbols[$0 - 1] }.joined(separator: ", ")
        var text = "Every week" + (days.isEmpty ? "" : " on \(days)")
        if let until = rule.until { text += " until \(model.format.day(until, style: "d MMM yyyy"))" }
        let zone = candidate.activity.timeZoneID
        if zone != model.preferences.timeZoneID { text += " · \(zone) time" }
        return text
    }

    private func flag(_ text: String, _ icon: String) -> some View {
        Label(text, systemImage: icon).font(ABBOFont.caption).foregroundStyle(.orange)
    }
}
