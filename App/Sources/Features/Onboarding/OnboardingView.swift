import SwiftUI
import ABBOCore

/// First launch (spec §10): welcome, profile, personalization, permissions. Everything can be changed later.
struct OnboardingView: View {
    @Environment(AppModel.self) private var model
    @State private var step = 0
    @State private var prefs = UserPreferences()
    @State private var keep: Set<UUID> = []
    @State private var goals: [Goal] = []
    @State private var notificationsAllowed = false
    @State private var microphoneAllowed = false

    var body: some View {
        VStack(spacing: 0) {
            Group {
                switch step {
                case 0: welcome
                case 1: profile
                case 2: personalization
                default: permissions
                }
            }
            .frame(maxWidth: 520)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(ABBOSpacing.xl)
            if step > 0 {
                HStack {
                    Button("Back") { step -= 1 }.buttonStyle(SecondaryButtonStyle())
                    Spacer()
                    HStack(spacing: 6) {
                        ForEach(1..<4) { index in
                            Circle().fill(index == step ? ABBOColor.primaryText : ABBOColor.border).frame(width: 7, height: 7)
                        }
                    }
                    Spacer()
                    if step == 2 { Button("Skip for now") { goals = []; step += 1 }.buttonStyle(SecondaryButtonStyle()) }
                    Button(step == 3 ? "Start using ABBO" : "Continue") {
                        if step == 3 { finish() } else { step += 1 }
                    }
                    .buttonStyle(PrimaryButtonStyle())
                    .frame(width: 200)
                    .disabled(step == 1 && prefs.displayName.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                .padding(ABBOSpacing.l)
            }
        }
        .background(ABBOColor.background)
        .onAppear {
            prefs = model.preferences
            if prefs.interfaceLanguage == "en", let code = Locale.current.language.languageCode?.identifier,
               supportedLanguages.contains(where: { $0.1 == code }) {
                prefs.interfaceLanguage = code
                prefs.notificationLanguage = code
            }
            keep = Set(model.categories.map(\.id))
        }
        .animation(.easeInOut(duration: 0.25), value: step)
    }

    private var welcome: some View {
        VStack(spacing: ABBOSpacing.l) {
            ABBOSphere().frame(width: 200, height: 200)
            Text("Welcome to").font(ABBOFont.title).foregroundStyle(ABBOColor.secondaryText)
            ABBOWordmark(size: 40)
            Text("Your calendar, tasks and reminders, organised by talking.")
                .font(ABBOFont.body).foregroundStyle(ABBOColor.secondaryText).multilineTextAlignment(.center)
            Button("Get started") { step = 1 }
                .buttonStyle(PrimaryButtonStyle())
                .frame(width: 240)
                .keyboardShortcut(.defaultAction)
        }
    }

    private var profile: some View {
        VStack(alignment: .leading, spacing: ABBOSpacing.m) {
            Text("About you").font(ABBOFont.largeTitle)
            TextField("Your name", text: $prefs.displayName).textFieldStyle(.roundedBorder).font(ABBOFont.headline)
            Picker("Language", selection: $prefs.interfaceLanguage) {
                ForEach(supportedLanguages, id: \.1) { Text($0.0).tag($0.1) }
            }
            .onChange(of: prefs.interfaceLanguage) { _, new in prefs.notificationLanguage = new }
            Picker("Time zone", selection: $prefs.timeZoneID) {
                ForEach(TimeZone.knownTimeZoneIdentifiers, id: \.self) { Text($0).tag($0) }
            }
            Toggle("24-hour clock", isOn: $prefs.uses24HourClock)
            Picker("Week starts on", selection: $prefs.firstWeekday) {
                Text("Monday").tag(2); Text("Sunday").tag(1)
            }
            Picker("Theme", selection: $prefs.appearance) {
                Text("Automatic").tag(AppearanceMode.automatic); Text("Light").tag(AppearanceMode.light); Text("Dark").tag(AppearanceMode.dark)
            }
            .pickerStyle(.segmented)
        }
    }

    private var personalization: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: ABBOSpacing.m) {
                Text("Make it yours").font(ABBOFont.largeTitle)
                Text("Categories you use").font(ABBOFont.headline)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 140))], alignment: .leading, spacing: ABBOSpacing.s) {
                    ForEach(model.categories, id: \.id) { category in
                        Toggle(isOn: Binding(get: { keep.contains(category.id) }, set: { on in
                            if on { keep.insert(category.id) } else { keep.remove(category.id) }
                        })) {
                            HStack { CategoryDot(color: Color(hex: category.colorHex)); Text(category.name) }
                        }
                        .toggleStyle(.checkbox)
                    }
                }
                Text("Goals (optional)").font(ABBOFont.headline).padding(.top, ABBOSpacing.s)
                Text("Goals only show progress. ABBO never adds anything to your calendar to reach them.")
                    .font(ABBOFont.callout).foregroundStyle(ABBOColor.secondaryText)
                ForEach($goals) { $goal in
                    HStack {
                        TextField("Goal", text: $goal.title)
                        TextField("Target", value: $goal.target, format: .number).frame(width: 50)
                        Picker("", selection: $goal.unit) {
                            Text("hours").tag(GoalUnit.hours); Text("sessions").tag(GoalUnit.sessions)
                        }
                        .labelsHidden().frame(width: 100)
                        Text("per week").foregroundStyle(ABBOColor.secondaryText)
                        Button { goals.removeAll { $0.id == goal.id } } label: { Image(systemName: "minus.circle") }
                            .buttonStyle(.borderless)
                    }
                }
                HStack {
                    ForEach(suggestions, id: \.0) { suggestion in
                        Button("+ \(suggestion.0)") { goals.append(suggestion.1) }.buttonStyle(SecondaryButtonStyle())
                    }
                }
            }
        }
    }

    private var suggestions: [(String, Goal)] {
        func category(_ name: String) -> [UUID] { model.categories.filter { $0.name == name }.map(\.id) }
        return [
            ("Gym", Goal(title: "Gym", categoryIDs: category("Gym"), measure: .scheduled, period: .week, unit: .sessions, target: 4)),
            ("Study", Goal(title: "Study", categoryIDs: category("University"), measure: .scheduled, period: .week, unit: .hours, target: 10)),
            ("Training", Goal(title: "Training", categoryIDs: category("Training"), measure: .scheduled, period: .week, unit: .sessions, target: 5)),
        ]
    }

    private var permissions: some View {
        VStack(alignment: .leading, spacing: ABBOSpacing.m) {
            Text("Connections").font(ABBOFont.largeTitle)
            permissionRow("Notifications", "So reminders and alarms reach you.", granted: notificationsAllowed) {
                notificationsAllowed = await model.notifications.requestAuthorization()
            }
            permissionRow("Microphone and speech", "Only while you dictate or talk to ABBO.", granted: microphoneAllowed) {
                microphoneAllowed = await model.speech.requestPermissions()
            }
            Card {
                HStack {
                    Text("Canvas").font(ABBOFont.headline)
                    Spacer()
                    Text("Not connected").foregroundStyle(ABBOColor.secondaryText)
                }
                Text("You can connect Canvas later in Settings › Connected Apps, if Loyola enables access tokens or the calendar feed.")
                    .font(ABBOFont.caption).foregroundStyle(ABBOColor.secondaryText)
            }
            Card {
                HStack {
                    Text("Chat").font(ABBOFont.headline)
                    Spacer()
                    Text("Free").foregroundStyle(ABBOColor.secondaryText)
                }
                Text("Write to ABBO to add, move or delete things. It uses Apple Intelligence on this Mac when it's on, at no cost. A Claude API key is optional.")
                    .font(ABBOFont.caption).foregroundStyle(ABBOColor.secondaryText)
            }
        }
    }

    private func permissionRow(_ title: String, _ detail: String, granted: Bool, request: @escaping () async -> Void) -> some View {
        Card {
            HStack {
                VStack(alignment: .leading) {
                    Text(title).font(ABBOFont.headline)
                    Text(detail).font(ABBOFont.caption).foregroundStyle(ABBOColor.secondaryText)
                }
                Spacer()
                if granted {
                    Label("Allowed", systemImage: "checkmark").foregroundStyle(ABBOColor.secondaryText)
                } else {
                    Button("Allow") { Task { await request() } }.buttonStyle(SecondaryButtonStyle())
                }
            }
        }
    }

    private func finish() {
        for category in model.categories where !keep.contains(category.id) {
            model.deleteCategory(category.id)
        }
        let kept = model.categories.filter { keep.contains($0.id) }
        let validGoals = goals.filter { !$0.title.trimmingCharacters(in: .whitespaces).isEmpty && $0.target > 0 }
        model.completeOnboarding(prefs, categories: kept, goals: validGoals)
    }
}
