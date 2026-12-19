import SwiftUI
import UniformTypeIdentifiers
import ABBOCore

/// The conversation with ABBO (spec §13, §22, §51). Also used compact in the calendar's side panel.
struct ChatView: View {
    @Environment(AppModel.self) private var model
    var compact = false

    var body: some View {
        VStack(spacing: 0) {
            if !model.isAIConfigured {
                NotConfiguredNotice()
            }
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: ABBOSpacing.m) {
                        if model.todaysMessages.isEmpty {
                            EmptyChat(compact: compact)
                        }
                        ForEach(groupedByDay, id: \.0) { day, messages in
                            Text(day)
                                .font(ABBOFont.caption)
                                .foregroundStyle(ABBOColor.secondaryText)
                                .frame(maxWidth: .infinity)
                                .padding(.top, ABBOSpacing.s)
                            ForEach(messages) { message in
                                MessageRow(message: message, compact: compact)
                                    .id(message.id)
                            }
                        }
                        if model.isSending {
                            HStack(spacing: ABBOSpacing.s) {
                                ABBOSphere(state: .processing).frame(width: 28, height: 28)
                                Text("Working on it…").font(ABBOFont.callout).foregroundStyle(ABBOColor.secondaryText)
                            }
                            .id("sending")
                        }
                    }
                    .padding(compact ? ABBOSpacing.m : ABBOSpacing.l)
                    .frame(maxWidth: 760)
                    .frame(maxWidth: .infinity)
                }
                .onChange(of: model.todaysMessages.count) { _, _ in
                    withAnimation { proxy.scrollTo(model.todaysMessages.last?.id, anchor: .bottom) }
                }
                .onChange(of: model.isSending) { _, sending in
                    if sending { withAnimation { proxy.scrollTo("sending", anchor: .bottom) } }
                }
                .onAppear {
                    if let target = model.highlightedMessageID {
                        proxy.scrollTo(target, anchor: .center)
                    } else {
                        proxy.scrollTo(model.todaysMessages.last?.id, anchor: .bottom)
                    }
                }
            }
            Composer(compact: compact)
        }
        .background(ABBOColor.background)
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in
            Task { @MainActor in model.refreshDay() }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.refreshDay()
        }
        .onReceive(Timer.publish(every: 60, on: .main, in: .common).autoconnect()) { _ in
            model.refreshDay()
        }
    }

    private var groupedByDay: [(String, [Message])] {
        var groups: [(String, [Message])] = []
        let format = model.format
        for message in model.todaysMessages {
            let label = format.day(message.createdAt, style: "EEEE d MMMM yyyy")
            if groups.last?.0 == label {
                groups[groups.count - 1].1.append(message)
            } else {
                groups.append((label, [message]))
            }
        }
        return groups
    }
}

private struct NotConfiguredNotice: View {
    @Environment(AppModel.self) private var model
    @State private var showingExamples = false

    var body: some View {
        HStack(alignment: .top, spacing: ABBOSpacing.s) {
            Image(systemName: "sparkles")
            Text(text)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button("Examples") { showingExamples.toggle() }
                .buttonStyle(.borderless)
                .popover(isPresented: $showingExamples) {
                    Text(LocalAssistantExamples.text(language: model.preferences.interfaceLanguage))
                        .padding(ABBOSpacing.m)
                        .frame(width: 340)
                }
        }
        .font(ABBOFont.callout)
        .foregroundStyle(ABBOColor.secondaryText)
        .padding(ABBOSpacing.m)
        .background(ABBOColor.secondaryBackground)
    }

    private var text: String {
        if model.localModelReady {
            return "Free mode: ABBO understands your messages with an AI model that runs on this Mac (\(model.localModel.model)), offline and at no cost. Replies take a few seconds."
        }
        if model.appleInterpreter.isAvailable {
            return "Free mode: ABBO understands your messages with Apple Intelligence, on this Mac, at no cost. Write what to add, move, delete or mark done."
        }
        return "Free mode: ABBO understands simple sentences like \"Gym tomorrow at 6pm for an hour\". For better understanding, turn on Apple Intelligence in System Settings › Apple Intelligence & Siri."
    }
}

enum LocalAssistantExamples {
    static func text(language: String) -> String {
        if language == "it" {
            return "• Palestra domani alle 18 per un'ora\n• Ricordami di chiamare mamma venerdì alle 10\n• Consegna tesina entro il 20 gennaio\n• Lezione lunedì dalle 9 alle 11\n• Sposta la palestra alle 19\n• Cancella il dentista di giovedì\n• Ho finito la tesina\n• Cosa ho domani?\n• Annulla"
        }
        return "• Gym tomorrow at 6pm for an hour\n• Remind me to call mom Friday at 10\n• Essay deadline by January 20\n• Class Monday from 9 to 11\n• Move gym to 7pm\n• Delete dentist on Thursday\n• Done essay\n• What do I have tomorrow?\n• Undo"
    }
}

private struct EmptyChat: View {
    @Environment(AppModel.self) private var model
    let compact: Bool

    var body: some View {
        VStack(spacing: ABBOSpacing.m) {
            ABBOSphere(state: sphereState).frame(width: compact ? 90 : 150, height: compact ? 90 : 150)
            Text(greeting).font(compact ? ABBOFont.headline : ABBOFont.title)
            Text("Ask me to plan, move or remind you of anything.")
                .font(ABBOFont.callout)
                .foregroundStyle(ABBOColor.secondaryText)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, compact ? ABBOSpacing.l : 80)
    }

    private var sphereState: SphereState {
        if case .listening = model.speech.state { return .listening(level: model.speech.level) }
        return .idle
    }

    private var greeting: String {
        let name = model.preferences.displayName
        let hour = model.calendar.component(.hour, from: Date())
        let base = hour < 12 ? "Good morning" : hour < 18 ? "Good afternoon" : "Good evening"
        return name.isEmpty ? base : "\(base), \(name)"
    }
}

struct MessageRow: View {
    @Environment(AppModel.self) private var model
    let message: Message
    let compact: Bool
    @State private var editing = false
    @State private var editText = ""

    var body: some View {
        VStack(alignment: message.role == .user ? .trailing : .leading, spacing: ABBOSpacing.s) {
            if message.role == .user {
                HStack {
                    Spacer(minLength: compact ? 30 : 120)
                    VStack(alignment: .trailing, spacing: ABBOSpacing.xs) {
                        Text(message.text)
                            .textSelection(.enabled)
                            .padding(.horizontal, 14).padding(.vertical, 10)
                            .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(ABBOColor.userBubble))
                        meta
                    }
                }
            } else {
                HStack(alignment: .top, spacing: ABBOSpacing.s) {
                    if message.isError {
                        Image(systemName: "exclamationmark.triangle").foregroundStyle(ABBOColor.error)
                    }
                    VStack(alignment: .leading, spacing: ABBOSpacing.xs) {
                        Text(LocalizedStringKey(message.text))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        meta
                    }
                    .padding(.trailing, compact ? 10 : 80)
                }
            }
            ForEach(message.attachmentIDs, id: \.self) { id in
                if let attachment = model.attachment(id) { AttachmentChip(attachment: attachment) }
            }
            ForEach(message.batchIDs, id: \.self) { batch in
                OperationCard(batchID: batch)
            }
            if let decisionID = message.pendingDecisionID {
                DecisionButtons(decisionID: decisionID)
            }
        }
        .frame(maxWidth: .infinity, alignment: message.role == .user ? .trailing : .leading)
        .background(model.highlightedMessageID == message.id ? ABBOColor.secondaryBackground : .clear)
        .contextMenu {
            Button("Copy") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(message.text, forType: .string)
            }
            if message.role == .user {
                Button("Edit and resend…") { editText = message.text; editing = true }
            }
            Button("Delete message", role: .destructive) { model.deleteMessage(message) }
        }
        .sheet(isPresented: $editing) {
            VStack(alignment: .leading, spacing: ABBOSpacing.m) {
                Text("Edit message").font(ABBOFont.title)
                Text("If this message already changed your calendar, those changes are undone first, then the new text is sent.")
                    .font(ABBOFont.callout).foregroundStyle(ABBOColor.secondaryText)
                TextEditor(text: $editText).frame(height: 100).border(ABBOColor.border)
                HStack {
                    Spacer()
                    Button("Cancel") { editing = false }.keyboardShortcut(.cancelAction)
                    Button("Resend") {
                        editing = false
                        Task { await model.editAndResend(message, newText: editText) }
                    }
                    .keyboardShortcut(.defaultAction)
                }
            }
            .padding(ABBOSpacing.l)
            .frame(width: 440)
        }
    }

    private var meta: some View {
        HStack(spacing: ABBOSpacing.xs) {
            if message.inputMode != .text { Image(systemName: "mic") }
            Text(model.format.time(message.createdAt))
        }
        .font(ABBOFont.caption)
        .foregroundStyle(ABBOColor.secondaryText)
    }
}

struct AttachmentChip: View {
    let attachment: Attachment
    var body: some View {
        Button {
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: attachment.storedPath)])
        } label: {
            Label(attachment.fileName, systemImage: "doc")
                .font(ABBOFont.callout)
                .padding(.horizontal, 10).padding(.vertical, 6)
                .background(Capsule().stroke(ABBOColor.border))
        }
        .buttonStyle(.plain)
        .help("Show in Finder")
    }
}

/// What a chat request actually saved, with Edit, Undo and View in Calendar (spec §22, §52).
struct OperationCard: View {
    @Environment(AppModel.self) private var model
    let batchID: UUID

    var body: some View {
        let entries = model.historyEntries(batch: batchID)
        if !entries.isEmpty {
            let undone = entries.allSatisfy { $0.undoneBy != nil }
            Card {
                ForEach(entries) { entry in
                    let activity = entry.after ?? entry.before
                    HStack(spacing: ABBOSpacing.s) {
                        RoundedRectangle(cornerRadius: 2)
                            .fill(activity.map { model.color(for: $0) } ?? .gray)
                            .frame(width: 4, height: 34)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(activity?.title ?? "Settings").font(ABBOFont.headline)
                                .strikethrough(entry.undoneBy != nil)
                            Text(HistoryText.summary(entry, format: model.format))
                                .font(ABBOFont.caption).foregroundStyle(ABBOColor.secondaryText)
                        }
                        Spacer()
                    }
                }
                HStack(spacing: ABBOSpacing.s) {
                    if undone {
                        Text("Undone").font(ABBOFont.caption).foregroundStyle(ABBOColor.secondaryText)
                    } else {
                        if let id = entries.first(where: { $0.after != nil })?.activityID {
                            Button("Edit") { model.edit(activityID: id) }
                            Button("View in Calendar") { model.reveal(activityID: id) }
                        }
                        Button("Undo") { model.undo(batchID: batchID) }
                    }
                }
                .buttonStyle(SecondaryButtonStyle())
            }
            .frame(maxWidth: 460, alignment: .leading)
        }
    }
}

/// Lets the user settle a pending question by hand, for example a Canvas change that needs a decision.
private struct DecisionButtons: View {
    @Environment(AppModel.self) private var model
    let decisionID: UUID

    var body: some View {
        let decision = model.store.records(PendingDecision.self, kind: .pendingDecision).first { $0.id == decisionID }
        if let decision {
            if let resolution = decision.resolution {
                Text("Decided: \(resolution)").font(ABBOFont.caption).foregroundStyle(ABBOColor.secondaryText)
            } else {
                HStack {
                    if let id = decision.activityID {
                        Button("Open item") { model.edit(activityID: id) }
                    }
                    Button("Keep my version") { model.resolveDecisionManually(decisionID, resolution: "kept as it is") }
                    Button("I'll handle it") { model.resolveDecisionManually(decisionID, resolution: "handled by hand") }
                }
                .buttonStyle(SecondaryButtonStyle())
            }
        }
    }
}

/// Text field, attachments, dictation and voice conversation (spec §23, §24).
struct Composer: View {
    @Environment(AppModel.self) private var model
    var compact = false
    @State private var importing = false
    @State private var preparing = false
    @FocusState private var focused: Bool
    @State private var usedDictation = false

    var body: some View {
        @Bindable var model = model
        VStack(alignment: .leading, spacing: ABBOSpacing.s) {
            if !model.pendingAttachments.isEmpty || preparing {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack {
                        ForEach(model.pendingAttachments, id: \.attachment.id) { prepared in
                            HStack(spacing: 4) {
                                Image(systemName: "doc")
                                Text(prepared.attachment.fileName).lineLimit(1)
                                Button {
                                    model.pendingAttachments.removeAll { $0.attachment.id == prepared.attachment.id }
                                } label: { Image(systemName: "xmark.circle.fill") }
                                .buttonStyle(.plain)
                                .accessibilityLabel("Remove attachment")
                            }
                            .font(ABBOFont.caption)
                            .padding(.horizontal, 10).padding(.vertical, 5)
                            .background(Capsule().fill(ABBOColor.secondaryBackground))
                        }
                        if preparing { ProgressView().controlSize(.small) }
                    }
                }
            }
            if case .listening = model.speech.state {
                HStack(spacing: ABBOSpacing.s) {
                    ABBOSphere(state: .listening(level: model.speech.level)).frame(width: 28, height: 28)
                    Text(model.speech.transcript.isEmpty ? "Listening…" : model.speech.transcript)
                        .font(ABBOFont.callout).foregroundStyle(ABBOColor.secondaryText).lineLimit(2)
                }
            }
            if case .unavailable(let reason) = model.speech.state {
                Text(reason).font(ABBOFont.caption).foregroundStyle(ABBOColor.error)
            }
            HStack(alignment: .bottom, spacing: ABBOSpacing.s) {
                Button { importing = true } label: { Image(systemName: "plus").font(.title3) }
                    .buttonStyle(.plain)
                    .help("Attach files (PDF, images, documents, calendar files)")
                    .accessibilityLabel("Attach files")
                TextField("Message ABBO", text: $model.draft, axis: .vertical)
                    .textFieldStyle(.plain)
                    .lineLimit(1...6)
                    .focused($focused)
                    .onSubmit { send(.text) }
                Button { toggleDictation() } label: {
                    Image(systemName: isListening ? "stop.circle.fill" : "mic").font(.title3)
                }
                .buttonStyle(.plain)
                .help(isListening ? "Stop dictation" : "Dictate")
                .accessibilityLabel(isListening ? "Stop dictation" : "Dictate")
                if !compact {
                    Button {
                        model.voiceConversation.toggle()
                        if !model.voiceConversation { model.speech.stopSpeaking() }
                    } label: {
                        Image(systemName: "waveform").font(.title3)
                            .foregroundStyle(model.voiceConversation ? ABBOColor.primaryText : ABBOColor.secondaryText)
                    }
                    .buttonStyle(.plain)
                    .help("Voice conversation: replies are spoken and sent when you stop talking")
                    .accessibilityLabel("Voice conversation")
                    .accessibilityAddTraits(model.voiceConversation ? .isSelected : [])
                }
                Button { send(.text) } label: {
                    Image(systemName: "arrow.up.circle.fill").font(.title2)
                }
                .buttonStyle(.plain)
                .disabled(model.isSending || (model.draft.trimmingCharacters(in: .whitespaces).isEmpty && model.pendingAttachments.isEmpty))
                .keyboardShortcut(.return, modifiers: .command)
                .accessibilityLabel("Send")
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
            .background(RoundedRectangle(cornerRadius: 22, style: .continuous).stroke(ABBOColor.border))
        }
        .padding(compact ? ABBOSpacing.s : ABBOSpacing.m)
        .frame(maxWidth: 760)
        .frame(maxWidth: .infinity)
        .fileImporter(isPresented: $importing, allowedContentTypes: AttachmentService.allowedTypes, allowsMultipleSelection: true) { result in
            guard case .success(let urls) = result else { return }
            attach(urls)
        }
        // Files and screenshots can also be dragged onto the chat or pasted with ⌘V.
        .dropDestination(for: URL.self) { urls, _ in
            attach(urls)
            return !urls.isEmpty
        }
        .onPasteCommand(of: [.fileURL, .png, .tiff, .image]) { _ in pasteFromClipboard() }
        .onAppear { if !compact { focused = true } }
    }

    private func attach(_ urls: [URL]) {
        preparing = true
        Task {
            for url in urls {
                let access = url.startAccessingSecurityScopedResource()
                defer { if access { url.stopAccessingSecurityScopedResource() } }
                do {
                    let prepared = try await AttachmentService.prepare(url, timeZone: model.preferences.timeZone)
                    model.pendingAttachments.append(prepared)
                } catch {
                    model.banner = "\(url.lastPathComponent) couldn't be read: \(error.localizedDescription)"
                }
            }
            preparing = false
        }
    }

    /// ⌘V: a copied file, or a copied picture (for example a screenshot taken with ⌃⇧⌘4).
    private func pasteFromClipboard() {
        let board = NSPasteboard.general
        if let urls = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty {
            attach(urls)
        } else if let image = NSImage(pasteboard: board), let tiff = image.tiffRepresentation,
                  let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
            let file = FileManager.default.temporaryDirectory.appending(path: "Pasted image \(Int(Date().timeIntervalSince1970)).png")
            if (try? png.write(to: file)) != nil { attach([file]) }
        } else if let text = board.string(forType: .string) {
            model.draft += text
        }
    }

    private var isListening: Bool {
        if case .listening = model.speech.state { return true }
        return false
    }

    private func toggleDictation() {
        if isListening {
            let text = model.speech.stopListening()
            if !text.isEmpty {
                model.draft = model.draft.isEmpty ? text : model.draft + " " + text
            }
            if model.voiceConversation { send(.voiceConversation) } else { usedDictation = true }
        } else {
            Task {
                guard await model.speech.requestPermissions() else {
                    model.banner = "ABBO needs microphone and speech recognition permission. You can allow it in System Settings › Privacy & Security."
                    return
                }
                await model.speech.startListening(language: model.preferences.interfaceLanguage)
            }
        }
    }

    private func send(_ mode: InputMode) {
        let effective: InputMode = (mode == .text && usedDictation) ? .dictation : mode
        usedDictation = false
        Task { await model.send(inputMode: effective) }
    }
}
