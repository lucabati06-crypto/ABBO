import Foundation
import UserNotifications
import ABBOCore

/// Keeps macOS notifications in step with the calendar (spec §38, §72 "Notifica dopo spostamento").
/// Identifiers are deterministic, so a moved event replaces its old alert instead of adding a second one.
@MainActor
final class NotificationScheduler: NSObject, UNUserNotificationCenterDelegate {
    private let center = UNUserNotificationCenter.current()
    private(set) var authorization: UNAuthorizationStatus = .notDetermined
    var onOpenActivity: ((UUID) -> Void)?

    override init() {
        super.init()
        center.delegate = self
    }

    func refreshAuthorization() async {
        authorization = await center.notificationSettings().authorizationStatus
    }

    /// Asks only when the user turns notifications on (spec §9: permissions requested at the right moment).
    func requestAuthorization() async -> Bool {
        let granted = (try? await center.requestAuthorization(options: [.alert, .sound, .badge])) ?? false
        await refreshAuthorization()
        return granted
    }

    func reschedule(alerts: [PlannedAlert], preferences: UserPreferences) async {
        await refreshAuthorization()
        let pending = await center.pendingNotificationRequests().map(\.identifier).filter { $0.hasPrefix("abbo.") }
        guard preferences.notificationsEnabled, authorization == .authorized || authorization == .provisional else {
            center.removePendingNotificationRequests(withIdentifiers: pending)
            return
        }
        let wanted = Set(alerts.map(\.identifier))
        center.removePendingNotificationRequests(withIdentifiers: pending.filter { !wanted.contains($0) })
        let existing = Set(pending)

        for alert in alerts where !existing.contains(alert.identifier) {
            let content = UNMutableNotificationContent()
            content.title = preferences.showSensitiveInNotifications ? alert.title : "ABBO"
            content.body = Self.body(for: alert, preferences: preferences)
            content.userInfo = ["activityID": alert.activityID.uuidString]
            switch alert.mode {
            case .persistentAlarm:
                // macOS has no persistent alarms for apps; the strongest available is a sound + active banner.
                content.sound = .defaultCritical
                content.interruptionLevel = .active
            case .sound:
                content.sound = .default
            case .vibration, .silent:
                content.sound = nil
                content.interruptionLevel = .passive
            case .disabled:
                continue
            }
            let parts = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute, .second], from: alert.fireDate)
            let request = UNNotificationRequest(identifier: alert.identifier, content: content,
                                                trigger: UNCalendarNotificationTrigger(dateMatching: parts, repeats: false))
            try? await center.add(request)
        }
    }

    static func body(for alert: PlannedAlert, preferences: UserPreferences) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: preferences.notificationLanguage)
        formatter.timeZone = preferences.timeZone
        formatter.dateFormat = preferences.uses24HourClock ? "HH:mm" : "h:mm a"
        let time = alert.occurrenceStart.map { formatter.string(from: $0) } ?? ""
        switch (preferences.notificationLanguage.prefix(2), alert.mode) {
        case ("it", .persistentAlarm): return "Sveglia"
        case ("es", .persistentAlarm): return "Alarma"
        case (_, .persistentAlarm): return "Alarm"
        case ("it", _): return time.isEmpty ? "Promemoria" : "Alle \(time)"
        case ("es", _): return time.isEmpty ? "Recordatorio" : "A las \(time)"
        default: return time.isEmpty ? "Reminder" : "At \(time)"
        }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .sound, .list]
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let idText = response.notification.request.content.userInfo["activityID"] as? String
        guard let id = idText.flatMap(UUID.init(uuidString:)) else { return }
        await MainActor.run { self.onOpenActivity?(id) }
    }
}
