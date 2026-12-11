import AppKit
import UserNotifications

/// "Transcript ready" notifications. Clicking one opens the transcript.
final class Notify: NSObject, UNUserNotificationCenterDelegate {
    static let shared = Notify()

    func setUp() {
        let c = UNUserNotificationCenter.current()
        c.delegate = self
        c.requestAuthorization(options: [.alert, .sound]) { ok, err in
            Log.info("notifications: \(ok ? "allowed" : "not allowed")\(err.map { " (\($0.localizedDescription))" } ?? "")")
        }
    }

    func transcriptReady(title: String, file: URL, hasNotes: Bool) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = hasNotes ? "Transcript and notes are ready." : "Transcript is ready."
        content.userInfo = ["file": file.path]
        let req = UNNotificationRequest(identifier: file.lastPathComponent, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(req)
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler done: @escaping () -> Void) {
        if let path = response.notification.request.content.userInfo["file"] as? String {
            NSWorkspace.shared.open(URL(fileURLWithPath: path))
        }
        done()
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler done: @escaping (UNNotificationPresentationOptions) -> Void) {
        done([.banner, .list])
    }
}
