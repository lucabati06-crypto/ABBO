import SwiftUI
import OSLog
import SwiftData
import ABBOCore
import LocalAuthentication
import UniformTypeIdentifiers

enum SidebarItem: Hashable {
    case chat, search, calendar, statistics, history, profile
    case category(UUID)
}

/// A manual change that overlaps something, waiting for the user's choice (spec §32).
struct ConflictPrompt: Identifiable {
    let id = UUID()
    let message: String
    let retry: () -> Void
}

/// What the activity editor should open with.
struct EditorRequest: Identifiable {
    let id = UUID()
    var activity: Activity
    var isNew: Bool
    /// When editing one occurrence of a series.
    var occurrenceStart: Date?
}

/// App-wide state shared by every screen. All data changes go through `engine`.
@MainActor
@Observable
final class AppModel {
    nonisolated static let log = Logger(subsystem: "com.lucabati.abbo", category: "chat")
    let store: SwiftDataCalendarStore
    let engine: CalendarEngine
    let executor: ToolExecutor
    let assistant: AssistantService
    let notifications = NotificationScheduler()
    let speech = SpeechService()
    let canvas = CanvasService()
    let appleInterpreter = AppleIntelligenceInterpreter()
    /// Free AI model on this Mac through Ollama. Used first when it is installed and running.
    let localModel = LocalModelInterpreter()
    /// Copies ABBO's items into Apple Calendar and Reminders, which sync for free through iCloud.
    let appleMirror = AppleCalendarMirror()
    private(set) var localModelReady = false
    let localAssistant: LocalAssistant

    private(set) var preferences: UserPreferences
    /// Bumped after every change so views re-read the store.
    private(set) var revision = 0
    var now = Date()

    // Navigation
    var selection: SidebarItem? = .chat
    var calendarMode: CalendarViewMode = .day
    var focusDate = Date()
    var filter = CategoryFilter.all
    var chatPanelOpen = false
    var searchQuery = ""
    var highlightedMessageID: UUID?
    /// History › Chats: the day shown.
    var historyChatDay: Date?
    var historyShowsChats = true
    /// Changes when a new day starts, so the chat starts empty again.
    private(set) var dayStamp = Date()

    // Sheets and prompts
    var editor: EditorRequest?
    var conflictPrompt: ConflictPrompt?
    var importProposal: ImportProposal?
    var banner: String?
    var showingNotifications = false
    var isLocked = false

    // Chat
    private(set) var messages: [Message] = []

    /// The chat starts empty every day; earlier days are in History › Chats.
    var todaysMessages: [Message] {
        let calendar = self.calendar
        let now = dayStamp
        return messages.filter { calendar.isDate($0.createdAt, inSameDayAs: now) }
    }

    /// Earlier days with chat messages, newest first.
    var pastChatDays: [(day: Date, messages: [Message])] {
        let calendar = self.calendar
        let today = calendar.startOfDay(for: dayStamp)
        var days: [Date: [Message]] = [:]
        for message in messages {
            let day = calendar.startOfDay(for: message.createdAt)
            if day < today { days[day, default: []].append(message) }
        }
        return days.keys.sorted(by: >).map { ($0, days[$0] ?? []) }
    }

    /// Call when the date may have changed (midnight, or the Mac waking up).
    func refreshDay() {
        let now = Date()
        if !calendar.isDate(now, inSameDayAs: dayStamp) { dayStamp = now }
    }

    /// Shows a message where it lives: today's chat, or its day in History.
    func reveal(message: Message) {
        highlightedMessageID = message.id
        if calendar.isDate(message.createdAt, inSameDayAs: dayStamp) {
            selection = .chat
        } else {
            historyChatDay = calendar.startOfDay(for: message.createdAt)
            historyShowsChats = true
            selection = .history
        }
    }
    private(set) var isSending = false
    var draft = ""
    var pendingAttachments: [AttachmentService.Prepared] = []
    var voiceConversation = false

    private var timer: Timer?
    private var canvasTimer: Timer?

    init(context: ModelContext) {
        store = SwiftDataCalendarStore(context: context)
        store.seedIfNeeded()
        engine = CalendarEngine(store: store)
        executor = ToolExecutor(engine: engine)
        localAssistant = LocalAssistant(engine: engine)
        let key = KeychainStore.read(.claudeAPIKey) ?? ""
        assistant = AssistantService(engine: engine, executor: executor, model: key.isEmpty ? nil : ClaudeClient(apiKey: key))
        preferences = store.preferences()
        calendarMode = preferences.defaultCalendarView
        isLocked = preferences.requireUnlock
        messages = loadMessages()

        executor.importProposal = { [weak self] proposal in self?.importProposal = proposal }
        executor.canvasSync = { [weak self] in
            guard let self else { return ["status": "failed"] }
            let result = await self.canvas.sync(engine: self.engine)
            self.changed()
            return ["status": "ok", "summary": .string(result.summary)]
        }
        notifications.onOpenActivity = { [weak self] id in self?.reveal(activityID: id) }

        timer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.now = Date() }
        }
        canvasTimer = Timer.scheduledTimer(withTimeInterval: 30 * 60, repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.syncCanvasQuietly() }
        }
        Task {
            await notifications.refreshAuthorization()
            await rescheduleNotifications()
            archiveStatisticsIfNeeded()
            if preferences.automaticBackups { BackupService.automaticBackup(store: store) }
            await syncCanvasQuietly()
        }
    }

    // MARK: - Derived data

    var categories: [ActivityCategory] { _ = revision; return store.categories(includeDeleted: false) }

    func category(_ id: UUID?) -> ActivityCategory? {
        guard let id else { return nil }
        return categories.first { $0.id == id }
    }

    func color(for activity: Activity) -> Color {
        category(activity.categoryID).map { Color(hex: $0.colorHex) } ?? Color(hex: "#8E8E93")
    }

    /// Occurrences for a view, after applying the category filter (the engine itself never filters).
    func occurrences(in window: DateInterval) -> [Occurrence] {
        _ = revision
        return engine.occurrences(in: window).filter { filter.allows($0.activity) }
    }

    var overdue: [OverdueTask] {
        _ = revision; _ = now
        return engine.overdueTasks().filter { filter.allows($0.activity) }
    }

    var inAppNotifications: [InAppNotification] {
        _ = revision
        return store.records(InAppNotification.self, kind: .notification).sorted { $0.createdAt > $1.createdAt }
    }

    var unreadNotificationCount: Int { inAppNotifications.filter { $0.readAt == nil }.count }

    var isAIConfigured: Bool { assistant.model != nil }

    /// How the chat understands messages right now.
    var chatModeDescription: String {
        _ = revision
        if isAIConfigured { return "Claude assistant (API key)" }
        if localModelReady { return "Free: AI model on this Mac (\(localModel.model))" }
        if appleInterpreter.isAvailable { return "Free: Apple Intelligence on this Mac" }
        return "Free: simple commands (\(appleInterpreter.statusText.lowercased()))"
    }

    var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = preferences.timeZone
        calendar.firstWeekday = preferences.firstWeekday
        calendar.locale = Locale(identifier: preferences.interfaceLanguage)
        return calendar
    }

    // MARK: - Change handling

    /// Call after any change: refreshes views, alerts and backups.
    func changed() {
        revision += 1
        preferences = store.preferences()
        Task { await rescheduleNotifications() }
        syncAppleCalendar()
    }

    /// Copies the current items into Apple Calendar and Reminders, when that is turned on.
    func syncAppleCalendar() {
        appleMirror.sync(activities: store.activities(includeDeleted: false), categories: store.categories(includeDeleted: false),
                         preferences: store.preferences())
    }

    /// After a restore or a full reset: re-read everything.
    func reloadAll() {
        store.seedIfNeeded()
        messages = loadMessages()
        filter = .all
        changed()
        isLocked = false
    }

    func rescheduleNotifications() async {
        // With the Apple Calendar copy on, Apple rings the alerts on Mac and iPhone; ABBO doesn't add a second one.
        await notifications.reschedule(alerts: appleMirror.handlesAlerts ? [] : engine.plannedAlerts(), preferences: preferences)
    }

    /// Runs a manual operation. On overlap, asks before saving anyway; never moves other items.
    @discardableResult
    func perform(_ label: String, _ operation: @escaping (_ allowOverlaps: Bool) -> OperationOutcome) -> OperationOutcome {
        let outcome = operation(false)
        handle(outcome, label: label, retry: { [weak self] in
            guard let self else { return }
            self.handle(operation(true), label: label, retry: nil)
        })
        return outcome
    }

    private func handle(_ outcome: OperationOutcome, label: String, retry: (() -> Void)?) {
        switch outcome {
        case .completed:
            changed()
        case .conflicts(let list):
            let names = Array(Set(list.map(\.existing.activity.title))).sorted().joined(separator: ", ")
            if let retry {
                conflictPrompt = ConflictPrompt(message: "This overlaps \(names). Nothing has been changed yet. Save anyway?", retry: retry)
            }
        case .alreadyApplied, .noChangeNeeded:
            break
        case .invalid(let issue):
            banner = "\(label) not saved: \(Self.describe(issue))"
        case .notFound:
            banner = "\(label) not saved: the item no longer exists."
        case .stale(let current):
            banner = "Can't undo: \"\(current.title)\" was changed again afterwards. Nothing was changed."
        case .failed(let message):
            banner = "\(label) failed and nothing was saved. \(message)"
        }
    }

    static func describe(_ issue: ValidationIssue) -> String {
        switch issue {
        case .emptyTitle: return "the title is empty."
        case .missingStart: return "it needs a start time."
        case .endBeforeStart: return "the end is before the start."
        case .missingDay: return "it needs a date."
        case .unknownCategory: return "the category no longer exists."
        case .invalidRecurrence(let detail): return "the repetition is invalid (\(detail))."
        case .notATask: return "only tasks and deadlines can be completed."
        }
    }

    // MARK: - Activities

    func newActivity(kind: ActivityKind = .event, start: Date? = nil, categoryID: UUID? = nil) {
        let begin = start ?? calendar.date(bySettingHour: max(8, calendar.component(.hour, from: Date()) + 1), minute: 0, second: 0, of: focusDate) ?? Date()
        var activity = Activity(title: "", kind: kind, timeZoneID: preferences.timeZoneID, categoryID: categoryID ?? filter.categoryIDs.first)
        switch kind {
        case .task, .deadline:
            activity.day = LocalDate(focusDate, in: preferences.timeZone)
        case .allDayEvent:
            activity.day = LocalDate(begin, in: preferences.timeZone)
        default:
            activity.start = begin
            activity.end = begin.addingTimeInterval(3600)
        }
        editor = EditorRequest(activity: activity, isNew: true)
    }

    func edit(_ occurrence: Occurrence) {
        guard let current = store.activity(id: occurrence.activity.id) else { return }
        editor = EditorRequest(activity: current, isNew: false, occurrenceStart: current.isRecurring ? occurrence.originalStart : nil)
    }

    func edit(activityID: UUID) {
        guard let current = store.activity(id: activityID), !current.isDeleted else {
            banner = "That item no longer exists."
            return
        }
        editor = EditorRequest(activity: current, isNew: false)
    }

    func save(_ activity: Activity, isNew: Bool) {
        if isNew {
            perform("Saving") { [engine] allow in engine.create(activity, actor: .user, allowOverlaps: allow) }
        } else {
            // Saving without changes doesn't create an empty history entry.
            if let current = store.activity(id: activity.id), current == activity { return }
            perform("Saving") { [engine] allow in engine.update(activity.id, actor: .user, allowOverlaps: allow) { $0 = activity } }
        }
    }

    func move(_ occurrence: Occurrence, to start: Date, end: Date?) {
        let activity = occurrence.activity
        if activity.isRecurring, let original = occurrence.originalStart {
            perform("Moving") { [engine] allow in
                engine.rescheduleOccurrence(seriesID: activity.id, originalStart: original, newStart: start, newEnd: end, actor: .user, allowOverlaps: allow)
            }
        } else {
            perform("Moving") { [engine] allow in engine.move(activity.id, toStart: start, newEnd: .some(end), actor: .user, allowOverlaps: allow) }
        }
    }

    func delete(_ occurrence: Occurrence, onlyThis: Bool) {
        let activity = occurrence.activity
        if onlyThis, activity.isRecurring, let original = occurrence.originalStart {
            perform("Deleting") { [engine] _ in engine.cancelOccurrence(seriesID: activity.id, originalStart: original, actor: .user) }
        } else {
            perform("Deleting") { [engine] _ in engine.delete(activity.id, actor: .user) }
        }
    }

    func duplicate(_ occurrence: Occurrence) {
        let start = occurrence.start.map { $0.addingTimeInterval(86_400) }
        perform("Duplicating") { [engine] allow in engine.duplicate(occurrence.activity.id, toStart: start, actor: .user, allowOverlaps: allow) }
    }

    func toggleCompleted(_ activity: Activity) {
        perform("Updating") { [engine] _ in engine.setCompleted(activity.id, activity.status != .completed, actor: .user) }
    }

    /// Gives an untimed task a time slot without removing its due date (spec §36).
    func schedule(_ activity: Activity, at start: Date, minutes: Int = 60) {
        perform("Scheduling") { [engine] allow in
            engine.update(activity.id, actor: .user, allowOverlaps: allow) {
                $0.start = start
                $0.end = start.addingTimeInterval(TimeInterval(minutes * 60))
                $0.day = nil
            }
        }
    }

    func undo(batchID: UUID) {
        perform("Undo") { [engine] allow in engine.undo(batchID: batchID, actor: .user, allowOverlaps: allow) }
    }

    func reveal(activityID: UUID) {
        guard let activity = store.activity(id: activityID) else { return }
        if let start = activity.start ?? activity.dueDate ?? activity.day?.startOfDay(in: preferences.timeZone) {
            focusDate = start
        }
        calendarMode = .day
        selection = .calendar
    }

    func goToToday() { focusDate = Date() }

    func step(_ direction: Int) {
        let component: Calendar.Component = switch calendarMode {
        case .day: .day
        case .week: .weekOfYear
        case .month: .month
        case .year: .year
        }
        focusDate = calendar.date(byAdding: component, value: direction, to: focusDate) ?? focusDate
    }

    // MARK: - Categories and preferences

    func saveCategory(_ category: ActivityCategory) {
        switch engine.saveCategory(category) {
        case .success: changed()
        case .failure(let error): banner = "Category not saved: \(error)"
        }
    }

    func deleteCategory(_ id: UUID) {
        perform("Deleting category") { [engine] _ in engine.deleteCategory(id, actor: .user) }
        filter.categoryIDs.remove(id)
    }

    func updatePreferences(_ mutate: (inout UserPreferences) -> Void) {
        switch engine.updatePreferences(actor: .user, mutate) {
        case .success(let updated):
            preferences = updated
            changed()
        case .failure(let error):
            banner = "Settings not saved: \(error)"
        }
    }

    func setAPIKey(_ key: String) {
        KeychainStore.save(key.trimmingCharacters(in: .whitespacesAndNewlines), for: .claudeAPIKey)
        let stored = KeychainStore.read(.claudeAPIKey) ?? ""
        assistant.model = stored.isEmpty ? nil : ClaudeClient(apiKey: stored)
        revision += 1
    }

    // MARK: - Chat

    private func loadMessages() -> [Message] {
        store.records(Message.self, kind: .message).filter { $0.deletedAt == nil }.sorted { $0.createdAt < $1.createdAt }
    }

    private func saveMessage(_ message: Message) {
        do {
            try store.saveRecords([message], kind: .message)
        } catch {
            banner = "The message couldn't be saved to history: \(error.localizedDescription)"
        }
        messages = loadMessages()
    }

    func send(inputMode: InputMode = .text) async {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        let attachments = pendingAttachments
        guard !text.isEmpty || !attachments.isEmpty, !isSending else { return }
        draft = ""
        pendingAttachments = []
        for prepared in attachments { try? store.saveRecords([prepared.attachment], kind: .attachment) }

        let userMessage = Message(role: .user, text: text.isEmpty ? "(attachment)" : text, inputMode: inputMode,
                                  attachmentIDs: attachments.map(\.attachment.id))
        refreshDay()
        let earlier = todaysMessages
        saveMessage(userMessage)

        // ICS files are read directly into an import preview, no AI needed.
        let icsEvents = attachments.compactMap(\.icsEvents).flatMap { $0 }
        if !icsEvents.isEmpty {
            let candidates = icsEvents.map { ImportCandidate(activity: $0.toActivity(source: .fileImport)) }
            importProposal = ImportProposal(candidates: ImportPlanner.annotate(candidates, engine: engine))
            saveMessage(Message(role: .assistant, text: "I found \(icsEvents.count) items in the calendar file. Review them in the preview; nothing is added until you confirm."))
            if attachments.allSatisfy({ $0.icsEvents != nil }) { return }
        }
        for warning in attachments.compactMap(\.warning) {
            saveMessage(Message(role: .assistant, text: warning, isError: true))
        }

        let reply: AssistantReply
        isSending = true
        if assistant.model == nil {
            // Free mode: Apple Intelligence on this Mac, or simple rules. No paid AI.
            let images = attachments.filter { UTType($0.attachment.contentType)?.conforms(to: .image) == true }
            var entries: [ScheduleGridEntry] = []
            for image in images { entries += await ScheduleImageReader.read(imageAt: image.attachment.storedPath) }
            Self.log.notice("Free chat: \(attachments.count) attachments, \(images.count) images, \(entries.count) timetable entries")
            if !entries.isEmpty {
                let result = ScheduleImport.build(entries: entries, message: text, now: Date(), defaultZone: preferences.timeZone,
                                                  categories: categories, engine: engine, fallbackLanguage: preferences.interfaceLanguage)
                localAssistant.rememberSchedule(zoneID: result.zoneID, from: result.from, until: result.until)
                importProposal = result.proposal
                isSending = false
                saveMessage(Message(role: .assistant, text: scheduleReply(result)))
                return
            }
            if !images.isEmpty, attachments.allSatisfy({ $0.icsEvents == nil }) {
                saveMessage(Message(role: .assistant, text: preferences.interfaceLanguage == "it"
                    ? "Nella foto non ho trovato un orario settimanale (giorni in alto e ore a sinistra). Senza la chiave Claude leggo solo quel tipo di immagine e i file calendario (.ics)."
                    : "I couldn't find a weekly timetable in the picture (days across the top, hours on the left). Without a Claude key I can only read that kind of picture and calendar files (.ics)."))
            } else if attachments.contains(where: { $0.icsEvents == nil }) {
                saveMessage(Message(role: .assistant, text: "Reading PDFs, photos and documents needs the Claude assistant (Settings › Memory & AI). Calendar files (.ics) work without it."))
            }
            guard !text.isEmpty else { isSending = false; return }
            let folded = text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
            let mentionsPicture = ["classi", "lezioni", "orario delle", "foto", "screenshot", "schedule", "classes", "timetable", "immagine", "picture"]
                .contains { folded.contains($0) }
            if images.isEmpty, mentionsPicture {
                isSending = false
                saveMessage(Message(role: .assistant, text: preferences.interfaceLanguage == "it" || folded.contains("classi") || folded.contains("lezioni")
                    ? "Non vedo nessuna foto allegata a questo messaggio. Aggiungila con il pulsante + accanto al campo di testo (oppure trascinala nella chat), poi rimanda il messaggio: leggo l'orario dalla foto e ti mostro un'anteprima."
                    : "I don't see a picture attached to this message. Add it with the + button next to the text field (or drag it onto the chat), then send again: I'll read the timetable and show you a preview."))
                return
            }
            // "Domani alle 10 dentista e alle 16 parrucchiere": several requests are handled one after the other.
            let parts = RuleBasedParser.parseAll(text, now: Date(), timeZone: preferences.timeZone, categories: categories,
                                                 fallbackLanguage: preferences.interfaceLanguage)
            if !localModelReady { localModelReady = await localModel.isAvailable() }
            let modelParts = localModelReady && LocalModelInterpreter.needsModel(parts)
                ? await localModel.interpret(text, now: Date(), timeZone: preferences.timeZone, categories: categories,
                                             existingTitles: upcomingTitles(), fallbackLanguage: preferences.interfaceLanguage)
                : nil
            if let modelParts {
                let combined = LocalModelInterpreter.combine(rules: parts, model: modelParts, existingTitles: upcomingTitles())
                reply = combined.count > 1 ? localAssistant.handleAll(combined, messageID: userMessage.id)
                    : localAssistant.handle(combined[0], messageID: userMessage.id)
            } else if parts.count > 1 {
                reply = localAssistant.handleAll(parts, messageID: userMessage.id)
            } else {
                let rules = parts.first ?? RuleBasedParser.parse(text, now: Date(), timeZone: preferences.timeZone, categories: categories,
                                                                 fallbackLanguage: preferences.interfaceLanguage)
                let smart = await appleInterpreter.interpret(text, rules: rules, now: Date(), timeZone: preferences.timeZone,
                                                             categories: categories.map(\.name))
                reply = localAssistant.handle(smart ?? rules, messageID: userMessage.id)
            }
        } else {
            reply = await assistant.send(text.isEmpty ? "Please look at the attached file." : text,
                                         documents: attachments.filter { $0.icsEvents == nil }.flatMap(\.blocks),
                                         messageID: userMessage.id, earlierMessages: earlier)
        }
        isSending = false
        saveMessage(Message(role: .assistant, text: reply.text, batchIDs: reply.batchIDs, isError: reply.isError))
        if !reply.batchIDs.isEmpty { changed() } else { revision += 1 }
        if voiceConversation || preferences.speakReplies {
            speech.speak(reply.text, rate: preferences.speechRate, voiceIdentifier: preferences.voiceIdentifier)
        }
    }

    /// Titles of what is coming up, so the local model names existing items the way they are saved.
    private func upcomingTitles() -> [String] {
        let soon = Date().addingTimeInterval(-86_400)
        var seen = Set<String>()
        return store.activities(includeDeleted: false)
            .filter { ($0.start ?? $0.dueDate ?? Date()) >= soon || $0.isRecurring }
            .map(\.title)
            .filter { seen.insert($0.lowercased()).inserted }
    }

    /// Checks for the local model when the app opens and loads it, so the first message is quick.
    func prepareLocalModel() async {
        _ = await appleMirror.askAgainIfNeeded()
        syncAppleCalendar()
        localModelReady = await localModel.isAvailable()
        if localModelReady { await localModel.warmUp(categories: store.categories(includeDeleted: false)) }
    }

    /// Summary of a timetable read from a picture, in the user's language. Nothing is saved until the preview is confirmed.
    private func scheduleReply(_ result: ScheduleImportResult) -> String {
        let format = format
        let zone = TimeZone(identifier: result.zoneID) ?? preferences.timeZone
        let from = format.day(result.from.startOfDay(in: zone).addingTimeInterval(43_200), style: "d MMMM yyyy")
        let until = result.until.map { format.day($0.startOfDay(in: zone).addingTimeInterval(43_200), style: "d MMMM yyyy") }
        let count = result.proposal.candidates.count
        let italian = result.language == "it" || (result.language != "en" && preferences.interfaceLanguage == "it")
        var text: String
        if italian {
            text = "Ho letto \(count) lezioni dalla foto. Si ripetono ogni settimana dal \(from)\(until.map { " al \($0)" } ?? "") nel fuso \(result.zoneID). Controlla gli orari nell'anteprima e premi Aggiungi: finché non confermi non salvo niente."
            if zone.identifier != preferences.timeZoneID {
                text += " Il calendario mostra le ore nel fuso \(preferences.timeZoneID), quindi le vedrai spostate, ma restano giuste a New Orleans."
            }
            for item in result.needsDays {
                let time = item.time.map { String(format: "%02d:%02d", $0.hour, $0.minute) } ?? ""
                let endTime = item.endTime.map { String(format: "%02d:%02d", $0.hour, $0.minute) }
                let range = endTime.map { "dalle \(time) alle \($0)" } ?? "alle \(time)"
                text += "\n\nPer \"\(item.title)\" \(range): in quali giorni? Scrivimi per esempio \"\(item.title) da lunedì a venerdì \(range)\"."
            }
        } else {
            text = "I read \(count) classes from the picture. They repeat weekly from \(from)\(until.map { " to \($0)" } ?? "") in \(result.zoneID) time. Check the times in the preview and press Add: nothing is saved until you confirm."
            for item in result.needsDays {
                let time = item.time.map { String(format: "%02d:%02d", $0.hour, $0.minute) } ?? ""
                text += "\n\nFor \"\(item.title)\" at \(time): which days? For example \"\(item.title) Monday and Wednesday 6 to 9\"."
            }
        }
        return text
    }

    /// Removes a message from the conversation. Never deletes the activities it created (spec §51).
    func deleteMessage(_ message: Message) {
        var removed = message
        removed.deletedAt = Date()
        saveMessage(removed)
    }

    /// Editing an already-processed message first undoes what it did, checking nothing changed since (spec §51).
    func editAndResend(_ message: Message, newText: String) async {
        if let index = messages.firstIndex(where: { $0.id == message.id }), index + 1 < messages.count {
            let reply = messages[index + 1]
            for batch in reply.batchIDs.reversed() {
                let outcome = engine.undo(batchID: batch, actor: .user)
                if case .stale(let current) = outcome {
                    banner = "Not resent: \"\(current.title)\" was changed after that message. Undo or edit it by hand first."
                    return
                }
            }
            changed()
        }
        var edited = message
        edited.deletedAt = Date()
        saveMessage(edited)
        draft = newText
        await send()
    }

    func historyEntries(batch: UUID) -> [HistoryEntry] {
        _ = revision
        return store.history().filter { $0.batchID == batch }
    }

    func attachment(_ id: UUID) -> Attachment? {
        store.records(Attachment.self, kind: .attachment).first { $0.id == id }
    }

    func commitImport(_ proposal: ImportProposal) {
        importProposal = nil
        perform("Import") { [engine] allow in ImportPlanner.commit(proposal, engine: engine, allowOverlaps: allow) }
        let count = proposal.candidates.filter(\.include).count
        saveMessage(Message(role: .assistant, text: preferences.interfaceLanguage == "it"
            ? "Ho aggiunto \(count) elementi. Puoi annullare tutta l'importazione dalla Cronologia."
            : "Imported \(count) items. You can undo the whole import from History."))
    }

    // MARK: - Notification centre

    func markRead(_ notification: InAppNotification) {
        var read = notification
        read.readAt = read.readAt ?? Date()
        try? store.saveRecords([read], kind: .notification)
        revision += 1
    }

    /// Decision notices open the conversation about that item (spec §41).
    func open(_ notification: InAppNotification) {
        markRead(notification)
        showingNotifications = false
        if notification.kind == .actionRequired {
            if !messages.contains(where: { $0.pendingDecisionID == notification.pendingDecisionID && notification.pendingDecisionID != nil }) {
                saveMessage(Message(role: .assistant, text: notification.body, pendingDecisionID: notification.pendingDecisionID))
            }
            selection = .chat
        } else if let id = notification.activityID {
            reveal(activityID: id)
        }
    }

    func resolveDecisionManually(_ decisionID: UUID, resolution: String) {
        guard var decision = store.records(PendingDecision.self, kind: .pendingDecision).first(where: { $0.id == decisionID }) else { return }
        decision.resolvedAt = Date()
        decision.resolution = resolution
        try? store.saveRecords([decision], kind: .pendingDecision)
        revision += 1
    }

    // MARK: - Canvas, statistics, security

    func syncCanvasQuietly() async {
        guard canvas.isConfigured else { return }
        let result = await canvas.sync(engine: engine)
        if result.changed { changed() } else { revision += 1 }
    }

    /// Archives last week's, month's and year's summaries once (spec §56). No notification unless asked.
    func archiveStatisticsIfNeeded() {
        var snapshots = store.records(StatisticsSnapshot.self, kind: .statistics)
        for period in GoalPeriod.allCases {
            let current = StatisticsCalculator.period(period, containing: Date(), timeZone: preferences.timeZone, firstWeekday: preferences.firstWeekday)
            let previous = StatisticsCalculator.period(period, containing: current.start.addingTimeInterval(-1), timeZone: preferences.timeZone, firstWeekday: preferences.firstWeekday)
            guard !snapshots.contains(where: { $0.period == period && $0.periodStart == previous.start }) else { continue }
            let report = StatisticsCalculator.report(activities: store.activities(includeDeleted: true), history: store.history(),
                                                     period: previous, now: Date(), timeZone: preferences.timeZone)
            let snapshot = StatisticsSnapshot(period: period, periodStart: previous.start, generatedAt: Date(), report: report)
            snapshots.append(snapshot)
            try? store.saveRecords([snapshot], kind: .statistics)
        }
    }

    func unlock() {
        let context = LAContext()
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            isLocked = false
            return
        }
        Task {
            if await Self.authenticate() { self.isLocked = false }
        }
    }

    /// LocalAuthentication answers on a background queue, so the callback must not be main-actor isolated.
    nonisolated private static func authenticate() async -> Bool {
        let context = LAContext()
        return await withCheckedContinuation { continuation in
            context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: "Unlock ABBO") { @Sendable success, _ in
                continuation.resume(returning: success)
            }
        }
    }

    func completeOnboarding(_ prefs: UserPreferences, categories: [ActivityCategory], goals: [Goal]) {
        for category in categories { _ = engine.saveCategory(category) }
        try? store.saveRecords(goals, kind: .goal)
        updatePreferences { current in
            current = prefs
            current.onboardingCompleted = true
        }
    }
}
