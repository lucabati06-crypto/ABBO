import SwiftUI
import AVFoundation
import UniformTypeIdentifiers
import ABBOCore

/// ABBO › Settings (⌘,). Every change is saved at once (spec §59).
struct SettingsView: View {
    var body: some View {
        TabView {
            GeneralSettings().tabItem { Label("General", systemImage: "person") }
            CalendarSettings().tabItem { Label("Calendar", systemImage: "calendar") }
            NotificationSettings().tabItem { Label("Notifications", systemImage: "bell") }
            VoiceSettings().tabItem { Label("Voice", systemImage: "waveform") }
            AISettings().tabItem { Label("Memory & AI", systemImage: "sparkles") }
            ConnectionsSettings().tabItem { Label("Connected Apps", systemImage: "link") }
            PrivacySettings().tabItem { Label("Privacy & Backup", systemImage: "lock") }
        }
        .frame(width: 620, height: 560)
    }
}

/// Binding to one preference field that saves through the engine.
@MainActor
func preferenceBinding<T>(_ model: AppModel, _ keyPath: WritableKeyPath<UserPreferences, T>) -> Binding<T> {
    Binding(get: { model.preferences[keyPath: keyPath] },
            set: { value in model.updatePreferences { $0[keyPath: keyPath] = value } })
}

let supportedLanguages = [("English", "en"), ("Italiano", "it"), ("Español", "es")]

private struct GeneralSettings: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Form {
            Section("Profile") {
                TextField("Name", text: preferenceBinding(model, \.displayName))
                Picker("Personality", selection: preferenceBinding(model, \.personality)) {
                    Text("Adapts to the moment").tag(PersonalityStyle.adaptive)
                    Text("Short and direct").tag(PersonalityStyle.concise)
                    Text("Warm and friendly").tag(PersonalityStyle.friendly)
                }
            }
            Section("Language & Region") {
                Picker("App language", selection: preferenceBinding(model, \.interfaceLanguage)) {
                    ForEach(supportedLanguages, id: \.1) { Text($0.0).tag($0.1) }
                }
                Picker("Notification language", selection: preferenceBinding(model, \.notificationLanguage)) {
                    ForEach(supportedLanguages, id: \.1) { Text($0.0).tag($0.1) }
                }
                Toggle("Answer in the language I write in", isOn: preferenceBinding(model, \.detectConversationLanguage))
                Picker("Time zone", selection: preferenceBinding(model, \.timeZoneID)) {
                    ForEach(TimeZone.knownTimeZoneIdentifiers, id: \.self) { Text($0).tag($0) }
                }
                Toggle("24-hour clock", isOn: preferenceBinding(model, \.uses24HourClock))
                Picker("Week starts on", selection: preferenceBinding(model, \.firstWeekday)) {
                    Text("Monday").tag(2); Text("Sunday").tag(1); Text("Saturday").tag(7)
                }
            }
            Section("Appearance") {
                Picker("Theme", selection: preferenceBinding(model, \.appearance)) {
                    Text("Automatic").tag(AppearanceMode.automatic)
                    Text("Light").tag(AppearanceMode.light)
                    Text("Dark").tag(AppearanceMode.dark)
                }
                .pickerStyle(.segmented)
                Toggle("Reduce motion", isOn: preferenceBinding(model, \.reduceMotion))
            }
        }
        .formStyle(.grouped)
    }
}

private struct CalendarSettings: View {
    @Environment(AppModel.self) private var model
    @State private var editing: ActivityCategory?

    var body: some View {
        Form {
            Section("Calendar") {
                Picker("Opens in", selection: preferenceBinding(model, \.defaultCalendarView)) {
                    Text("Day").tag(CalendarViewMode.day); Text("Week").tag(CalendarViewMode.week)
                    Text("Month").tag(CalendarViewMode.month); Text("Year").tag(CalendarViewMode.year)
                }
                Toggle("Ask how long an event lasts when I don't say", isOn: preferenceBinding(model, \.askForEventDuration))
            }
            Section("Categories") {
                ForEach(model.categories, id: \.id) { category in
                    HStack {
                        CategoryDot(color: Color(hex: category.colorHex))
                        Text(category.name)
                        if category.alerts != nil { Image(systemName: "bell").font(.caption).foregroundStyle(ABBOColor.secondaryText) }
                        Spacer()
                        Button("Edit") { editing = category }.buttonStyle(.borderless)
                    }
                }
                Button("Add category") {
                    editing = ActivityCategory(name: "", colorHex: "#8E8E93", sortOrder: model.categories.count)
                }
            }
        }
        .formStyle(.grouped)
        .sheet(item: $editing) { category in
            CategoryEditor(category: category, isNew: !model.categories.contains { $0.id == category.id }).environment(model)
        }
    }
}

private struct NotificationSettings: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Form {
            Section {
                Toggle("Notifications", isOn: preferenceBinding(model, \.notificationsEnabled))
                LabeledContent("macOS permission", value: permissionText)
                if model.notifications.authorization != .authorized {
                    Button("Ask macOS for permission") {
                        Task { _ = await model.notifications.requestAuthorization(); await model.rescheduleNotifications() }
                    }
                    Button("Open System Settings") {
                        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension")!)
                    }
                }
            }
            Section("Default alerts (used when a category or item has none of its own)") {
                AlertRulesEditor(rules: preferenceBinding(model, \.defaultAlerts))
            }
            Section {
                Toggle("Weekly summary notification", isOn: preferenceBinding(model, \.weeklySummaryNotification))
                Toggle("Show titles in notifications", isOn: preferenceBinding(model, \.showSensitiveInNotifications))
            } footer: {
                Text("On the Mac, \"Alarm\" alerts play a sound like a notification. Alarms that ring through silent mode and Focus need the iPhone version.")
            }
        }
        .formStyle(.grouped)
    }

    private var permissionText: String {
        switch model.notifications.authorization {
        case .authorized, .provisional, .ephemeral: return "Allowed"
        case .denied: return "Not allowed"
        case .notDetermined: return "Not asked yet"
        @unknown default: return "Unknown"
        }
    }
}

private struct VoiceSettings: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Form {
            Section("Spoken replies") {
                Toggle("Read replies aloud", isOn: preferenceBinding(model, \.speakReplies))
                Picker("Voice", selection: preferenceBinding(model, \.voiceIdentifier)) {
                    Text("System default").tag(String?.none)
                    ForEach(voices, id: \.identifier) { voice in
                        Text("\(voice.name) (\(voice.language))").tag(Optional(voice.identifier))
                    }
                }
                Slider(value: preferenceBinding(model, \.speechRate), in: 0.3...0.65) { Text("Speed") }
                Button("Test voice") {
                    model.speech.speak(testPhrase, rate: model.preferences.speechRate, voiceIdentifier: model.preferences.voiceIdentifier)
                }
            }
            Section {
                Text("Dictation uses Apple's speech recognition, on the device when available. The microphone is on only while you are dictating.")
                    .font(ABBOFont.callout).foregroundStyle(ABBOColor.secondaryText)
            }
        }
        .formStyle(.grouped)
    }

    private var voices: [AVSpeechSynthesisVoice] {
        let languages = Set(supportedLanguages.map(\.1))
        return AVSpeechSynthesisVoice.speechVoices()
            .filter { languages.contains(String($0.language.prefix(2))) }
            .sorted { ($0.language, $0.name) < ($1.language, $1.name) }
    }

    private var testPhrase: String {
        switch model.preferences.interfaceLanguage {
        case "it": return "Ciao, sono ABBO."
        case "es": return "Hola, soy ABBO."
        default: return "Hi, I'm ABBO."
        }
    }
}

private struct AISettings: View {
    @Environment(AppModel.self) private var model
    @State private var key = ""
    @State private var newRule = ""

    var body: some View {
        Form {
            Section {
                LabeledContent("Chat mode", value: model.chatModeDescription)
                SecureField("Claude API key", text: $key, prompt: Text("sk-ant-…"))
                HStack {
                    Button("Save key") { model.setAPIKey(key); key = "" }.disabled(key.isEmpty)
                    if model.isAIConfigured {
                        Button("Remove key", role: .destructive) { model.setAPIKey("") }
                    }
                }
            } header: {
                Text("Assistant")
            } footer: {
                Text("Optional. Without a key the chat is free and uses Apple Intelligence or simple commands; a key adds reading files and more complex requests. The key is stored only in your Mac's Keychain. Using the assistant is billed by Anthropic to your API account; ABBO stops when the monthly limit below is reached.")
            }
            Section("Models and spending") {
                Picker("Everyday model", selection: preferenceBinding(model, \.assistantModel)) {
                    Text("Claude Haiku 5.5 (cheapest)").tag("claude-haiku-5-5")
                    Text("Claude Sonnet 5.5").tag("claude-sonnet-5-5")
                }
                Picker("For files and complex requests", selection: preferenceBinding(model, \.complexAssistantModel)) {
                    Text("Claude Sonnet 5.5").tag("claude-sonnet-5-5")
                    Text("Claude Haiku 5.5").tag("claude-haiku-5-5")
                }
                TextField("Monthly limit (USD)", value: preferenceBinding(model, \.monthlySpendCapUSD), format: .number)
                let usage = model.assistant.monthUsage()
                LabeledContent("Used this month", value: String(format: "$%.2f", usage.costUSD))
                Stepper("Calendar days shared per message: \(model.preferences.assistantContextDays)",
                        value: preferenceBinding(model, \.assistantContextDays), in: 3...60)
            }
            Section("Memory") {
                Toggle("Learn my habits (always asks before saving)", isOn: preferenceBinding(model, \.learnPreferences))
                ForEach(memories) { entry in
                    HStack {
                        Text(entry.text)
                        Spacer()
                        Text(entry.kind == .operational ? "Rule" : "Fact").font(ABBOFont.caption).foregroundStyle(ABBOColor.secondaryText)
                        Button { delete(entry) } label: { Image(systemName: "trash") }
                            .buttonStyle(.borderless)
                            .accessibilityLabel("Forget")
                    }
                }
                HStack {
                    TextField("Add a rule, e.g. \"No meetings before 9\"", text: $newRule)
                    Button("Add") {
                        try? model.store.saveRecords([MemoryEntry(kind: .operational, text: newRule)], kind: .memory)
                        newRule = ""
                        model.changed()
                    }
                    .disabled(newRule.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
        .formStyle(.grouped)
    }

    private var memories: [MemoryEntry] {
        _ = model.revision
        return model.store.records(MemoryEntry.self, kind: .memory).filter { $0.deletedAt == nil }.sorted { $0.createdAt < $1.createdAt }
    }

    private func delete(_ entry: MemoryEntry) {
        var removed = entry
        removed.deletedAt = Date()
        try? model.store.saveRecords([removed], kind: .memory)
        model.changed()
    }
}

private struct ConnectionsSettings: View {
    @Environment(AppModel.self) private var model
    @State private var mode = CanvasService.Mode.apiToken
    @State private var baseURL = ""
    @State private var token = ""
    @State private var feedURL = ""
    @State private var status = ""
    @State private var syncing = false

    var body: some View {
        Form {
            AppleCalendarSection()
            Section {
                LabeledContent("Status", value: model.canvas.isConfigured ? "Connected" : "Not connected")
                if let last = model.canvas.lastSuccess {
                    LabeledContent("Last check", value: "\(model.format.day(last, style: "d MMM")) \(model.format.time(last))")
                }
                if let error = model.canvas.lastError {
                    Text(error).font(ABBOFont.caption).foregroundStyle(ABBOColor.error)
                }
                Picker("Connect with", selection: $mode) {
                    ForEach(CanvasService.Mode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                if mode == .apiToken {
                    TextField("Canvas address", text: $baseURL, prompt: Text("https://loyola.instructure.com"))
                    SecureField("Access token", text: $token)
                } else {
                    TextField("Calendar feed link (.ics)", text: $feedURL)
                }
                HStack {
                    Button("Save and check") { connect() }.disabled(syncing)
                    if model.canvas.isConfigured {
                        Button("Check now") { sync() }.disabled(syncing)
                        Button("Disconnect", role: .destructive) { model.canvas.disconnect(); status = "Disconnected."; model.changed() }
                    }
                    if syncing { ProgressView().controlSize(.small) }
                }
                if !status.isEmpty { Text(status).font(ABBOFont.caption) }
            } header: {
                Text("Canvas")
            } footer: {
                Text("ABBO only reads assignments and due dates. It never submits work or messages anyone. Your Loyola Canvas account doesn't currently show \"New Access Token\" or \"Calendar Feed\"; if Loyola IT enables either, paste it here.")
            }
        }
        .formStyle(.grouped)
        .onAppear {
            mode = model.canvas.mode
            baseURL = model.canvas.baseURL
            feedURL = model.canvas.feedURL
        }
    }

    private func connect() {
        model.canvas.mode = mode
        model.canvas.baseURL = baseURL.trimmingCharacters(in: .whitespaces)
        model.canvas.feedURL = feedURL.trimmingCharacters(in: .whitespaces)
        if !token.isEmpty { _ = KeychainStore.save(token.trimmingCharacters(in: .whitespaces), for: .canvasToken); token = "" }
        sync()
    }

    private func sync() {
        guard model.canvas.isConfigured else { status = "Fill in the fields above first."; return }
        syncing = true
        Task {
            let result = await model.canvas.sync(engine: model.engine)
            status = result.summary
            syncing = false
            model.changed()
        }
    }
}

private struct PrivacySettings: View {
    @Environment(AppModel.self) private var model
    @State private var exporting = false
    @State private var restoring = false
    @State private var confirmErase = false
    @State private var exportDocument: BackupDocument?
    @State private var status = ""

    var body: some View {
        Form {
            Section("Security") {
                Toggle("Require Touch ID or password to open ABBO", isOn: preferenceBinding(model, \.requireUnlock))
            }
            Section {
                Toggle("Automatic daily backup", isOn: preferenceBinding(model, \.automaticBackups))
                if let last = BackupService.latestAutomaticBackup {
                    LabeledContent("Last automatic backup", value: "\(model.format.day(last, style: "d MMM")) \(model.format.time(last))")
                }
                HStack {
                    Button("Export everything…") {
                        do {
                            exportDocument = BackupDocument(data: try BackupService.data(from: model.store))
                            exporting = true
                        } catch { status = "Export failed: \(error.localizedDescription)" }
                    }
                    Button("Restore from backup…") { restoring = true }
                    Button("Show backups") { NSWorkspace.shared.open(BackupService.folder) }
                }
                if !status.isEmpty { Text(status).font(ABBOFont.caption) }
            } header: {
                Text("Backup")
            } footer: {
                Text("Data is stored only on this Mac. iCloud sync between devices needs the paid Apple Developer Program and is not active.")
            }
            Section {
                Button("Delete all ABBO data…", role: .destructive) { confirmErase = true }
            }
        }
        .formStyle(.grouped)
        .fileExporter(isPresented: $exporting, document: exportDocument, contentType: .json, defaultFilename: "ABBO backup") { result in
            if case .failure(let error) = result { status = "Export failed: \(error.localizedDescription)" } else { status = "Exported." }
        }
        .fileImporter(isPresented: $restoring, allowedContentTypes: [.json, .data]) { result in
            guard case .success(let url) = result else { return }
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            do {
                // Safety copy of the current data before replacing it.
                let safety = BackupService.folder.appending(path: "ABBO-before-restore-\(Int(Date().timeIntervalSince1970)).abbobackup")
                try BackupService.data(from: model.store).write(to: safety, options: .atomic)
                try BackupService.restore(Data(contentsOf: url), into: model.store)
                model.reloadAll()
                status = "Restored from \(url.lastPathComponent)."
            } catch {
                status = "Nothing was changed: the file couldn't be restored (\(error.localizedDescription))."
            }
        }
        .confirmationDialog("Delete all ABBO data?", isPresented: $confirmErase) {
            Button("Delete everything", role: .destructive) {
                do {
                    try model.store.replaceAll(with: [])
                    model.reloadAll()
                    status = "All data deleted."
                } catch { status = "Nothing was deleted: \(error.localizedDescription)" }
            }
        } message: {
            Text("This removes activities, chat, memory, goals and settings from this Mac. Automatic backups in the backup folder are kept.")
        }
    }
}

struct BackupDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }
    var data: Data
    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws { data = configuration.file.regularFileContents ?? Data() }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: data) }
}

/// Profile page from the bottom of the sidebar (spec §12).
struct ProfileView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: ABBOSpacing.l) {
                HStack(spacing: ABBOSpacing.m) {
                    Image(systemName: "person.crop.circle.fill").font(.system(size: 56)).foregroundStyle(ABBOColor.secondaryText)
                    VStack(alignment: .leading) {
                        Text(model.preferences.displayName.isEmpty ? "Your profile" : model.preferences.displayName).font(ABBOFont.title)
                        Text("\(model.preferences.timeZoneID) · \(supportedLanguages.first { $0.1 == model.preferences.interfaceLanguage }?.0 ?? "English")")
                            .foregroundStyle(ABBOColor.secondaryText)
                    }
                }
                Card {
                    Text("This device").font(ABBOFont.headline)
                    Text("ABBO for Mac, version \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0")")
                    Text("Your data is stored on this Mac only.").font(ABBOFont.caption).foregroundStyle(ABBOColor.secondaryText)
                }
                Card {
                    Text("Status").font(ABBOFont.headline)
                    statusRow("Chat", model.chatModeDescription)
                    statusRow("Canvas", model.canvas.isConfigured ? "Connected" : "Not connected")
                    statusRow("Notifications", model.notifications.authorization == .authorized ? "Allowed" : "Not allowed yet")
                    statusRow("iCloud sync", "Not available without the paid Apple Developer Program")
                }
                SettingsLink { Text("Open Settings") }.buttonStyle(SecondaryButtonStyle())
            }
            .padding(ABBOSpacing.l)
            .frame(maxWidth: 700, alignment: .leading)
        }
    }

    private func statusRow(_ title: String, _ value: String) -> some View {
        HStack(alignment: .top) {
            Text(title).frame(width: 110, alignment: .leading)
            Text(value).foregroundStyle(ABBOColor.secondaryText)
        }
        .font(ABBOFont.callout)
    }
}

/// Copy to Apple Calendar and Reminders: free sync through the user's iCloud, Apple's widgets and alerts.
private struct AppleCalendarSection: View {
    @Environment(AppModel.self) private var model
    @State private var working = false

    var body: some View {
        let mirror = model.appleMirror
        Section {
            Toggle("Copy to Apple Calendar and Reminders", isOn: Binding(
                get: { mirror.isEnabled && mirror.hasAccess },
                set: { on in
                    working = true
                    Task {
                        if on {
                            if await mirror.enable() { model.changed() }
                        } else {
                            mirror.disable()
                            model.changed()
                        }
                        working = false
                    }
                }))
                .disabled(working)
            if let account = mirror.accountName {
                LabeledContent("Saved in", value: account)
            }
            if !mirror.status.isEmpty {
                Text(mirror.status).font(ABBOFont.caption).foregroundStyle(ABBOColor.secondaryText)
            }
        } header: {
            Text("Apple Calendar and Reminders")
        } footer: {
            Text("Events go to a calendar called ABBO, reminders, alarms and tasks to a Reminders list called ABBO. With iCloud on, they reach your iPhone for free, show in Apple's widgets and ring with Apple's alerts (ABBO then doesn't send its own).")
        }
    }
}
