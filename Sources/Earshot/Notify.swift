import AppKit
import UserNotifications

/// "Transcript ready" notifications. Clicking one opens the transcript; "Copy Notes Link" copies the notes doc link.
final class Notify: NSObject, UNUserNotificationCenterDelegate {
    static let shared = Notify()

    func setUp() {
        let c = UNUserNotificationCenter.current()
        c.delegate = self
        let copy = UNNotificationAction(identifier: "copyLink", title: "Copy Notes Link", options: [])
        let open = UNNotificationAction(identifier: "openDoc", title: "Open Notes Doc", options: [.foreground])
        c.setNotificationCategories([UNNotificationCategory(identifier: "withDoc", actions: [copy, open], intentIdentifiers: [])])
        c.requestAuthorization(options: [.alert, .sound]) { ok, err in
            Log.info("notifications: \(ok ? "allowed" : "not allowed")\(err.map { " (\($0.localizedDescription))" } ?? "")")
        }
    }

    func transcriptReady(title: String, file: URL, hasNotes: Bool, link: String? = nil) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = hasNotes ? "Transcript and notes are ready." : "Transcript is ready."
        content.userInfo = ["file": file.path]
        if let link {
            content.body = "Transcript and notes are ready, with a shareable notes link."
            content.userInfo["link"] = link
            content.categoryIdentifier = "withDoc"
        }
        let req = UNNotificationRequest(identifier: file.lastPathComponent, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(req)
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler done: @escaping () -> Void) {
        let info = response.notification.request.content.userInfo
        let link = info["link"] as? String
        switch response.actionIdentifier {
        case "copyLink":
            if let link { DispatchQueue.main.async { NotesDoc.copy(link) } }
        case "openDoc":
            if let link, let url = URL(string: link) { NSWorkspace.shared.open(url) }
        default:
            if let path = info["file"] as? String { NSWorkspace.shared.open(URL(fileURLWithPath: path)) }
        }
        done()
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler done: @escaping (UNNotificationPresentationOptions) -> Void) {
        done([.banner, .list])
    }
}
