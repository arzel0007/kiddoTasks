import Foundation

#if canImport(UserNotifications)
import UserNotifications
#endif

/// Schedules local banners for family events detected from cloud sync.
///
/// Free-tier fallback until APNs / paid Developer Program remote pushes are
/// available: works whenever the app is alive (foreground → suppressed by the
/// delegate since the UI already shows it; background → banner + sound).
/// Respects `FamilySettings.enableNotifications` (the existing toggle).
enum LocalFamilyNotifier {

    /// Coalesce sync bursts. No-op when notifications are
    /// disabled in family settings or the permission was not granted.
    static func notify(_ events: [FamilyChangeEvent], enabled: Bool, grouped: Bool = false) {
        guard enabled, !events.isEmpty else { return }
        #if canImport(UserNotifications)
        let center = UNUserNotificationCenter.current()
        center.getNotificationSettings { settings in
            switch settings.authorizationStatus {
            case .authorized, .provisional: break
            #if os(iOS)
            case .ephemeral: break
            #endif
            default: return
            }
            for event in events.prefix(grouped ? 1 : events.count) {
                let content = UNMutableNotificationContent()
                content.title = grouped && events.count > 1 ? "Family activity" : event.title
                content.body = grouped ? FamilyInbox.summary(events) : event.body
                if grouped {
                    content.threadIdentifier = "family-activity"
                    content.userInfo = ["route": "inbox"]
                }
                content.sound = .default
                let id = "kiddo-\(event.kind.rawValue)-\(UUID().uuidString)"
                let request = UNNotificationRequest(
                    identifier: id, content: content, trigger: nil
                )
                center.add(request)
            }
        }
        #endif
    }
}
