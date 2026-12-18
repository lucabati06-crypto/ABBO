import SwiftUI
import SwiftData
import ABBOCore

@main
struct ABBOApp: App {
    private let container: ModelContainer
    @State private var model: AppModel

    init() {
        // Local only: iCloud sync needs the paid Apple Developer Program (see ROADMAP.md).
        let configuration = ModelConfiguration("ABBO", cloudKitDatabase: .none)
        do {
            container = try ModelContainer(for: StoredRecord.self, configurations: configuration)
        } catch {
            fatalError("ABBO could not open its database: \(error)")
        }
        _model = State(initialValue: AppModel(context: container.mainContext))
    }

    var body: some Scene {
        WindowGroup("ABBO", id: "main") {
            RootView()
                .environment(model)
                .preferredColorScheme(model.colorScheme)
                .frame(minWidth: 900, minHeight: 600)
                .task { await model.prepareLocalModel() }
                // After a long pause the model leaves memory: load it again as soon as ABBO is in front.
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                    Task { await model.prepareLocalModel() }
                }
        }
        .modelContainer(container)
        .commands { ABBOCommands(model: model) }

        Settings {
            SettingsView()
                .environment(model)
                .preferredColorScheme(model.colorScheme)
        }
    }
}

extension AppModel {
    var colorScheme: ColorScheme? {
        switch preferences.appearance {
        case .light: return .light
        case .dark: return .dark
        case .automatic: return nil
        }
    }
}

/// Keyboard shortcuts (spec §11, Mac).
struct ABBOCommands: Commands {
    let model: AppModel

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("New Event") { model.newActivity(kind: .event) }
                .keyboardShortcut("n", modifiers: .command)
            Button("New Task") { model.newActivity(kind: .task) }
                .keyboardShortcut("n", modifiers: [.command, .shift])
        }
        CommandMenu("Calendar") {
            Button("Today") { model.selection = .calendar; model.goToToday() }
                .keyboardShortcut("t", modifiers: .command)
            Button("Previous") { model.step(-1) }
                .keyboardShortcut(.leftArrow, modifiers: .command)
            Button("Next") { model.step(1) }
                .keyboardShortcut(.rightArrow, modifiers: .command)
            Divider()
            Button("Day") { model.selection = .calendar; model.calendarMode = .day }
                .keyboardShortcut("1", modifiers: .command)
            Button("Week") { model.selection = .calendar; model.calendarMode = .week }
                .keyboardShortcut("2", modifiers: .command)
            Button("Month") { model.selection = .calendar; model.calendarMode = .month }
                .keyboardShortcut("3", modifiers: .command)
            Button("Year") { model.selection = .calendar; model.calendarMode = .year }
                .keyboardShortcut("4", modifiers: .command)
            Divider()
            Button("Show Chat Panel") { model.chatPanelOpen.toggle() }
                .keyboardShortcut("j", modifiers: .command)
        }
        CommandGroup(after: .sidebar) {
            Button("Chat") { model.selection = .chat }
                .keyboardShortcut("l", modifiers: .command)
            Button("Search") { model.selection = .search }
                .keyboardShortcut("f", modifiers: .command)
            Button("History") { model.selection = .history }
                .keyboardShortcut("y", modifiers: .command)
        }
    }
}
