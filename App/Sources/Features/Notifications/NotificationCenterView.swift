import SwiftUI
import ABBOCore

/// ABBO's own notification centre (spec §41): All, Unread, Action required, Informational.
struct NotificationCenterView: View {
    @Environment(AppModel.self) private var model
    @State private var filter = Filter.all

    enum Filter: Hashable { case all, unread, action, info }

    var body: some View {
        VStack(alignment: .leading, spacing: ABBOSpacing.s) {
            HStack {
                Text("Notifications").font(ABBOFont.headline)
                Spacer()
                if model.unreadNotificationCount > 0 {
                    Button("Mark all read") {
                        for item in model.inAppNotifications where item.readAt == nil { model.markRead(item) }
                    }
                    .buttonStyle(.borderless)
                    .font(ABBOFont.caption)
                }
            }
            Picker("Show", selection: $filter) {
                Text("All").tag(Filter.all)
                Text("Unread").tag(Filter.unread)
                Text("Action").tag(Filter.action)
                Text("Info").tag(Filter.info)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            let items = filtered
            if items.isEmpty {
                Text("Nothing here.").font(ABBOFont.callout).foregroundStyle(ABBOColor.secondaryText)
                    .frame(maxWidth: .infinity, minHeight: 80)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(items) { item in
                            Button { model.open(item) } label: {
                                HStack(alignment: .top, spacing: ABBOSpacing.s) {
                                    Circle().fill(item.readAt == nil ? ABBOColor.primaryText : .clear).frame(width: 7, height: 7).padding(.top, 6)
                                    VStack(alignment: .leading, spacing: 2) {
                                        HStack {
                                            Text(item.title).font(ABBOFont.callout.weight(.semibold))
                                            if item.kind == .actionRequired {
                                                Text("Action required").font(.system(size: 9, weight: .semibold))
                                                    .padding(.horizontal, 5).padding(.vertical, 1)
                                                    .background(Capsule().stroke(ABBOColor.border))
                                            }
                                        }
                                        Text(item.body).font(ABBOFont.caption).foregroundStyle(ABBOColor.secondaryText).lineLimit(3)
                                        Text("\(model.format.day(item.createdAt, style: "d MMM")) \(model.format.time(item.createdAt))")
                                            .font(.system(size: 10)).foregroundStyle(ABBOColor.secondaryText)
                                    }
                                    Spacer(minLength: 0)
                                }
                                .padding(.vertical, 6)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            Divider()
                        }
                    }
                }
                .frame(maxHeight: 420)
            }
        }
        .padding(ABBOSpacing.m)
        .frame(width: 360)
    }

    private var filtered: [InAppNotification] {
        model.inAppNotifications.filter { item in
            switch filter {
            case .all: return true
            case .unread: return item.readAt == nil
            case .action: return item.kind == .actionRequired
            case .info: return item.kind == .informational
            }
        }
    }
}
