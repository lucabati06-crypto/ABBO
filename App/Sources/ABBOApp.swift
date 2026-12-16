import SwiftUI
import SwiftData
import ABBOCore

@main
struct ABBOApp: App {
    private let container: ModelContainer
    @State private var model: AppModel

    init() {
        // Local-only for now. CloudKit sync is switched on in version 0.8.
        let configuration = ModelConfiguration("ABBO", cloudKitDatabase: .none)
        do {
            container = try ModelContainer(for: StoredRecord.self, configurations: configuration)
        } catch {
            fatalError("ABBO could not open its database: \(error)")
        }
        _model = State(initialValue: AppModel(context: container.mainContext))
    }

    var body: some Scene {
        WindowGroup {
            HomeView()
                .environment(model)
                .preferredColorScheme(model.colorScheme)
        }
        .modelContainer(container)
    }
}

/// App-wide state shared by every screen.
@MainActor
@Observable
final class AppModel {
    let engine: CalendarEngine
    private(set) var preferences: UserPreferences

    init(context: ModelContext) {
        let store = SwiftDataCalendarStore(context: context)
        store.seedIfNeeded()
        engine = CalendarEngine(store: store)
        preferences = store.preferences()
    }

    var colorScheme: ColorScheme? {
        switch preferences.appearance {
        case .light: return .light
        case .dark: return .dark
        case .automatic: return nil
        }
    }

    var categories: [ABBOCore.Category] {
        engine.store.categories(includeDeleted: false)
    }

    func setAppearance(_ mode: AppearanceMode) {
        if case .success(let updated) = engine.updatePreferences(actor: .user, { $0.appearance = mode }) {
            preferences = updated
        }
    }
}
