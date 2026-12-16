import SwiftUI
import ABBOCore

struct RootView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Group {
            if model.isLocked {
                LockView()
            } else if !model.preferences.onboardingCompleted {
                OnboardingView()
            } else {
                MainView()
            }
        }
        .environment(\.locale, Locale(identifier: model.preferences.interfaceLanguage))
    }
}

struct LockView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: ABBOSpacing.l) {
            ABBOSphere().frame(width: 120)
            ABBOWordmark(size: 26)
            Button("Unlock") { model.unlock() }
                .buttonStyle(PrimaryButtonStyle())
                .frame(width: 200)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(ABBOColor.background)
        .onAppear { model.unlock() }
    }
}

struct MainView: View {
    @Environment(AppModel.self) private var model
    @State private var columns = NavigationSplitViewVisibility.all

    var body: some View {
        @Bindable var model = model
        NavigationSplitView(columnVisibility: $columns) {
            SidebarView()
                .navigationSplitViewColumnWidth(min: 200, ideal: 240, max: 320)
        } detail: {
            detail
                .toolbar { TopBarItems() }
        }
        .sheet(item: $model.editor) { request in
            ActivityEditorView(request: request)
        }
        .sheet(item: $model.importProposal) { proposal in
            ImportPreviewView(proposal: proposal)
        }
        .alert("Overlap", isPresented: Binding(get: { model.conflictPrompt != nil }, set: { if !$0 { model.conflictPrompt = nil } })) {
            Button("Save anyway") { model.conflictPrompt?.retry(); model.conflictPrompt = nil }
            Button("Cancel", role: .cancel) { model.conflictPrompt = nil }
        } message: {
            Text(model.conflictPrompt?.message ?? "")
        }
        .overlay(alignment: .bottom) {
            if let banner = model.banner {
                BannerView(text: banner) { model.banner = nil }
                    .padding(.bottom, ABBOSpacing.l)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.easeOut(duration: 0.2), value: model.banner)
    }

    @ViewBuilder
    private var detail: some View {
        switch model.selection ?? .chat {
        case .chat: ChatView()
        case .search: SearchView()
        case .calendar, .category: CalendarContainerView()
        case .statistics: StatsGoalsView()
        case .history: HistoryView()
        case .profile: ProfileView()
        }
    }
}

/// Bell and gear at the top right (spec §12).
struct TopBarItems: ToolbarContent {
    @Environment(AppModel.self) private var model

    var body: some ToolbarContent {
        @Bindable var model = model
        ToolbarItem(placement: .principal) {
            ABBOWordmark(size: 15)
        }
        ToolbarItemGroup(placement: .primaryAction) {
            Button {
                model.showingNotifications.toggle()
            } label: {
                Image(systemName: model.unreadNotificationCount > 0 ? "bell.badge" : "bell")
            }
            .help("Notifications")
            .accessibilityLabel(model.unreadNotificationCount > 0 ? "Notifications, \(model.unreadNotificationCount) unread" : "Notifications")
            .popover(isPresented: $model.showingNotifications, arrowEdge: .bottom) {
                NotificationCenterView().environment(model)
            }
            SettingsLink {
                Image(systemName: "gearshape")
            }
            .help("Settings")
            .accessibilityLabel("Settings")
        }
    }
}

struct BannerView: View {
    let text: String
    let dismiss: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: ABBOSpacing.s) {
            Image(systemName: "exclamationmark.circle")
            Text(text).frame(maxWidth: .infinity, alignment: .leading)
            Button(action: dismiss) { Image(systemName: "xmark") }
                .buttonStyle(.plain)
                .accessibilityLabel("Dismiss")
        }
        .font(ABBOFont.callout)
        .padding(ABBOSpacing.m)
        .frame(maxWidth: 520)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: ABBOSpacing.cornerSmall))
        .overlay(RoundedRectangle(cornerRadius: ABBOSpacing.cornerSmall).stroke(ABBOColor.border))
        .shadow(color: .black.opacity(0.08), radius: 10, y: 4)
    }
}
