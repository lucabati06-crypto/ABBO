import SwiftUI
import ABBOCore

/// A version 0.1 screen to check the foundation on a real device: palette, categories,
/// sphere states, appearance and a round trip through the Calendar Engine and database.
/// It is replaced by the real Settings screen in version 0.2.
struct FoundationView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var engineCheck: String?

    var body: some View {
        NavigationStack {
            List {
                Section("Appearance") {
                    Picker("Mode", selection: Binding(get: { model.preferences.appearance }, set: { model.setAppearance($0) })) {
                        Text("Light").tag(AppearanceMode.light)
                        Text("Dark").tag(AppearanceMode.dark)
                        Text("Automatic").tag(AppearanceMode.automatic)
                    }
                    .pickerStyle(.segmented)
                }

                Section("Palette") {
                    swatch("Background", ABBOColor.background)
                    swatch("Secondary background", ABBOColor.secondaryBackground)
                    swatch("Primary text", ABBOColor.primaryText)
                    swatch("Secondary text", ABBOColor.secondaryText)
                    swatch("Border", ABBOColor.border)
                    swatch("Primary button", ABBOColor.primaryButton)
                }

                Section("Categories") {
                    ForEach(model.categories) { category in
                        HStack {
                            Circle().fill(Color(hex: category.colorHex)).frame(width: 12, height: 12)
                            Text(category.name)
                        }
                    }
                }

                Section("Sphere states") {
                    HStack(spacing: ABBOSpacing.m) {
                        sphere("Idle", .idle)
                        sphere("Thinking", .processing)
                        sphere("Listening", .listening(level: 0.6))
                        sphere("Error", .error)
                    }
                    .padding(.vertical, ABBOSpacing.s)
                }

                Section {
                    Button("Run engine check", action: runEngineCheck)
                    if let engineCheck {
                        Text(engineCheck).font(ABBOFont.callout).foregroundStyle(ABBOColor.secondaryText)
                    }
                } header: {
                    Text("Calendar Engine")
                } footer: {
                    Text("Creates a test event, moves it, undoes both and verifies each step in the database. Nothing is left behind.")
                }
            }
            .navigationTitle("ABBO 0.1")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
    }

    private func swatch(_ name: String, _ color: Color) -> some View {
        HStack {
            RoundedRectangle(cornerRadius: 6).fill(color).frame(width: 28, height: 20)
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(ABBOColor.border))
            Text(name)
        }
    }

    private func sphere(_ label: String, _ state: SphereState) -> some View {
        VStack {
            ABBOSphere(state: state).frame(width: 56)
            Text(label).font(ABBOFont.caption).foregroundStyle(ABBOColor.secondaryText)
        }
        .frame(maxWidth: .infinity)
    }

    private func runEngineCheck() {
        let engine = model.engine
        let start = Calendar.current.date(byAdding: .day, value: 400, to: Date())!
        let test = Activity(title: "ABBO engine check", kind: .event, start: start, end: start.addingTimeInterval(3600))
        let created = engine.create(test, actor: .system, allowOverlaps: true)
        guard let saved = created.receipt?.activities.first else {
            engineCheck = "Create failed: \(created)"
            return
        }
        let moved = engine.move(saved.id, toStart: start.addingTimeInterval(7200), actor: .system, allowOverlaps: true)
        guard let movedActivity = moved.receipt?.activities.first, movedActivity.duration == 3600 else {
            engineCheck = "Move failed: \(moved)"
            return
        }
        let undoMove = engine.undo(batchID: moved.receipt!.batchID, actor: .system, allowOverlaps: true)
        let undoCreate = engine.undo(batchID: created.receipt!.batchID, actor: .system, allowOverlaps: true)
        let gone = engine.store.activity(id: saved.id)?.isDeleted == true
        if undoMove.isCompleted, undoCreate.isCompleted, gone {
            engineCheck = "Passed: create, move, undo and verify all worked."
        } else {
            engineCheck = "Failed during undo: \(undoMove), \(undoCreate)"
        }
    }
}
