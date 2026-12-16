import SwiftUI
import ABBOCore

/// The main conversation screen in its empty state (spec §10). The AI is connected in version 0.5;
/// until then, sending explains that chat is not configured instead of pretending to answer.
struct HomeView: View {
    @Environment(AppModel.self) private var model
    @State private var draft = ""
    @State private var notice: String?
    @State private var showingFoundation = false

    var body: some View {
        VStack(spacing: 0) {
            TopBar(onSettings: { showingFoundation = true })
            Spacer()
            greeting
            Spacer()
            if let notice {
                Text(notice)
                    .font(ABBOFont.callout)
                    .foregroundStyle(ABBOColor.secondaryText)
                    .padding(.horizontal, ABBOSpacing.l)
                    .padding(.bottom, ABBOSpacing.s)
                    .transition(.opacity)
            }
            Composer(text: $draft, onSend: send)
                .padding(.horizontal, ABBOSpacing.m)
                .padding(.bottom, ABBOSpacing.s)
        }
        .background(ABBOColor.background.ignoresSafeArea())
        .sheet(isPresented: $showingFoundation) {
            FoundationView().environment(model)
        }
    }

    private var greeting: some View {
        VStack(spacing: ABBOSpacing.l) {
            ABBOSphere(state: .idle)
                .frame(width: 140)
            VStack(spacing: ABBOSpacing.xs) {
                Text(model.preferences.displayName.isEmpty ? "Hi." : "Hi, \(model.preferences.displayName).")
                    .font(ABBOFont.title)
                Text("How can I help you?")
                    .font(ABBOFont.title)
                    .foregroundStyle(ABBOColor.secondaryText)
            }
        }
        .foregroundStyle(ABBOColor.primaryText)
    }

    private func send() {
        guard !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        withAnimation {
            notice = "Chat with ABBO is not configured yet. It arrives in version 0.5; your message was not sent."
        }
    }
}

struct TopBar: View {
    var onSettings: () -> Void

    var body: some View {
        HStack {
            Button {} label: { Image(systemName: "line.3.horizontal") }
                .accessibilityLabel("Menu")
                .disabled(true)
            Spacer()
            ABBOWordmark(size: 20)
            Spacer()
            HStack(spacing: ABBOSpacing.m) {
                Button {} label: { Image(systemName: "bell") }
                    .accessibilityLabel("Notifications")
                    .disabled(true)
                Button(action: onSettings) { Image(systemName: "gearshape") }
                    .accessibilityLabel("Settings")
            }
        }
        .font(.system(size: 20, weight: .regular))
        .foregroundStyle(ABBOColor.primaryText)
        .buttonStyle(.plain)
        .padding(.horizontal, ABBOSpacing.l)
        .padding(.vertical, ABBOSpacing.m)
    }
}

/// The message field with attachment, microphone and send controls (spec §10).
struct Composer: View {
    @Binding var text: String
    var onSend: () -> Void

    var body: some View {
        HStack(alignment: .bottom, spacing: ABBOSpacing.s) {
            Button {} label: {
                Image(systemName: "plus")
                    .frame(width: 36, height: 36)
                    .overlay(Circle().stroke(ABBOColor.border))
            }
            .accessibilityLabel("Add attachment")
            .disabled(true)

            TextField("Message ABBO...", text: $text, axis: .vertical)
                .lineLimit(1...6)
                .font(ABBOFont.body)
                .padding(.vertical, 8)
                .onSubmit(onSend)

            Button {} label: { Image(systemName: "mic").frame(width: 32, height: 36) }
                .accessibilityLabel("Dictate")
                .disabled(true)

            Button(action: onSend) {
                Image(systemName: "paperplane")
                    .foregroundStyle(ABBOColor.primaryButtonText)
                    .frame(width: 36, height: 36)
                    .background(Circle().fill(ABBOColor.primaryButton))
            }
            .accessibilityLabel("Send")
        }
        .buttonStyle(.plain)
        .foregroundStyle(ABBOColor.primaryText)
        .padding(6)
        .background(
            RoundedRectangle(cornerRadius: 26, style: .continuous)
                .fill(ABBOColor.background)
                .overlay(RoundedRectangle(cornerRadius: 26, style: .continuous).stroke(ABBOColor.border))
        )
    }
}
