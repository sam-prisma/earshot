import AppKit
import UserNotifications

/// "Transcript ready" notifications. Clicking one opens the transcript; "Copy Notes Link" copies the notes doc link.
final class Notify: NSObject, UNUserNotificationCenterDelegate {
    static let shared = Notify()

    func installDelegate() {
        UNUserNotificationCenter.current().delegate = self
        let c = UNUserNotificationCenter.current()
        let copy = UNNotificationAction(identifier: "copyLink", title: "Copy Notes Link", options: [])
        let open = UNNotificationAction(identifier: "openDoc", title: "Open Notes Doc", options: [.foreground])
        let make = UNNotificationAction(identifier: "makeDoc", title: "Make Claude Doc", options: [.authenticationRequired])
        let enable = UNNotificationAction(identifier: "enableRecording", title: "Turn On Auto-Record", options: [.authenticationRequired])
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
        content.body = "\(app) is using your mic. Turn on Auto-Record to record this call."
        content.categoryIdentifier = "recordingOff"
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "recordingOff", content: content, trigger: nil)) { error in
            if let error { Log.info("reminder failed: \(error)") }
            else { Log.info("recording reminder sent: \(app)") }
        }
    }

    static func clearReminder() {
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: ["recordingOff"])
    }

    func notesUnavailable() {
        let content = UNMutableNotificationContent()
        content.title = "Claude Doc unavailable"
        content.body = "The saved notes data for this call is no longer available."
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "docUnavailable", content: content, trigger: nil))
    }

    func transcriptReady(title: String, file: URL, hasNotes: Bool, id: String, link: String? = nil, error: String? = nil) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = hasNotes ? "Transcript and notes are ready." : "Transcript is ready."
        content.userInfo = ["file": file.path]
        if let error {
            content.body = error
        } else if let link {
            content.body = "Transcript and notes are ready, with a shareable notes link."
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
        case "enableRecording":
            Settings.autoRecord = true
            Settings.d.synchronize()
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
            if let link, let url = URL(string: link) { NSWorkspace.shared.open(url) }
        default:
            if info["update"] as? Bool == true {
                DispatchQueue.main.async { _ = NSApp.delegate?.applicationShouldHandleReopen?(NSApp, hasVisibleWindows: false) }
            }
            if let path = info["file"] as? String { NSWorkspace.shared.open(URL(fileURLWithPath: path)) }
        }
        done()
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler done: @escaping (UNNotificationPresentationOptions) -> Void) {
        done([.banner, .list])
    }
}
