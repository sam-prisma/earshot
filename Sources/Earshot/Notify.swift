import AppKit
import UserNotifications

/// "Transcript ready" notifications. Clicking one opens the transcript; "Copy Notes Link" copies the notes doc link.
final class Notify: NSObject, UNUserNotificationCenterDelegate {
    static let shared = Notify()

    func installDelegate() {
        UNUserNotificationCenter.current().delegate = self
        let c = UNUserNotificationCenter.current()
        let copy = UNNotificationAction(identifier: "copyLink", title: "Copy Claude page link", options: [.authenticationRequired])
        let open = UNNotificationAction(identifier: "openDoc", title: "Open Claude page", options: [.foreground])
        let make = UNNotificationAction(identifier: "makeDoc", title: "Make Claude page", options: [.authenticationRequired])
        let enable = UNNotificationAction(identifier: "openRecorder", title: "Open Earshot", options: [.authenticationRequired])
        c.setNotificationCategories([
            UNNotificationCategory(identifier: "notesReady", actions: [make], intentIdentifiers: []),
            UNNotificationCategory(identifier: "withDoc", actions: [copy, open], intentIdentifiers: []),
            UNNotificationCategory(identifier: "recordingOff", actions: [enable], intentIdentifiers: []),
        ])
    }

    func setUp() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { ok, err in
            Log.info("notifications: \(ok ? "allowed" : "not allowed")\(err.map { " (\($0.localizedDescription))" } ?? "")")
        }
    }

    func recordingOff(app: String) {
        let content = UNMutableNotificationContent()
        content.title = "Recording is off"
        content.body = "\(app) is using your mic. Open Earshot to use your recording choice."
        content.categoryIdentifier = "recordingOff"
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "recordingOff", content: content, trigger: nil)) { error in
            if let error { Log.info("reminder failed: code \((error as NSError).code)") }
            else { Log.info("recording reminder sent: \(app)") }
        }
    }

    static func clearReminder() {
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: ["recordingOff"])
    }

    func notesUnavailable() {
        let content = UNMutableNotificationContent()
        content.title = "Claude page unavailable"
        content.body = "The saved notes data for this call is no longer available."
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "docUnavailable", content: content, trigger: nil))
    }

    func transcriptReady(title: String, file: URL, hasNotes: Bool, id: String, link: String? = nil, error: String? = nil) {
        let content = UNMutableNotificationContent()
        content.title = "Earshot"
        content.body = hasNotes ? "Transcript and notes are ready." : "Transcript is ready."
        content.userInfo = ["file": file.path]
        if let error {
            content.body = error
        } else if let link {
            content.body = "Your transcript, notes and Claude page are ready."
            content.userInfo["link"] = link
            content.categoryIdentifier = "withDoc"
        } else if hasNotes {
            content.categoryIdentifier = "notesReady"
            content.userInfo["id"] = id
        }
        let req = UNNotificationRequest(identifier: file.lastPathComponent, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(req)
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler done: @escaping () -> Void) {
        let info = response.notification.request.content.userInfo
        let link = info["link"] as? String
        switch response.actionIdentifier {
        case "openRecorder", "enableRecording":
            DispatchQueue.main.async { ReminderAgent.openRecorder() }
        case "makeDoc":
            if let id = info["id"] as? String {
                let pending = Settings.d.stringArray(forKey: "pendingDocClicks") ?? []
                Settings.d.set(pending + [id], forKey: "pendingDocClicks")
                Settings.d.synchronize()
                DispatchQueue.main.async { ReminderAgent.openRecorder() }
            }
        case "copyLink":
            if let link { DispatchQueue.main.async { NotesDoc.copy(link) } }
        case "openDoc":
            if let link, NotesDoc.firstLink(in: link) == link, let url = URL(string: link) { NSWorkspace.shared.open(url) }
        default:
            if response.notification.request.content.categoryIdentifier == "recordingOff" {
                DispatchQueue.main.async { ReminderAgent.openRecorder() }
            }
            if info["update"] as? Bool == true {
                DispatchQueue.main.async { _ = NSApp.delegate?.applicationShouldHandleReopen?(NSApp, hasVisibleWindows: false) }
            }
            if let path = info["file"] as? String {
                Settings.d.set(URL(fileURLWithPath: path).lastPathComponent, forKey: "pendingNotesFile")
                Settings.d.synchronize()
                DispatchQueue.main.async { ReminderAgent.openRecorder() }
            }
        }
        done()
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler done: @escaping (UNNotificationPresentationOptions) -> Void) {
        done([.banner, .list])
    }
}
