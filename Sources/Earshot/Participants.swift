import AppKit
import ApplicationServices
import Foundation

/// Names shown in the call window (video tiles, participant lists), read through the Accessibility API.
/// Works the same way for Zoom, Teams, Slack, FaceTime and web calls in Chrome, Edge, Arc and other Chromium
/// browsers. Only short strings that look like a person's name are kept; the notes model filters them again.
/// Needs the Accessibility permission. Best effort: an app that hides its tiles from Accessibility gives nothing.
enum Participants {
    static var enabled: Bool { Settings.d.object(forKey: "readParticipants") as? Bool ?? true }
    static var trusted: Bool { AXIsProcessTrusted() }

    /// Shows the system prompt that sends the user to Privacy & Security > Accessibility.
    static func requestAccess() {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
    }

    /// The call app's main process for a bundle id that may belong to a helper (Chrome Helper, Teams WebView).
    static func mainApp(for bundleID: String?) -> NSRunningApplication? {
        guard let bundleID, !bundleID.isEmpty else { return nil }
        let prefixes = (CallApps.native + CallApps.browsers).map(\.prefix)
        let prefix = prefixes.first { bundleID.hasPrefix($0) } ?? bundleID
        var apps = NSWorkspace.shared.runningApplications.filter {
            ($0.bundleIdentifier ?? "").hasPrefix(prefix) && $0.activationPolicy == .regular
        }
        if apps.isEmpty, bundleID.hasPrefix("com.apple.WebKit") {
            apps = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.Safari")
        }
        return apps.first
    }

    static func canSample(isBrowser: Bool, insidePage: Bool, role: String) -> Bool {
        (!isBrowser || insidePage) && !["AXTextField", "AXTextArea", "AXComboBox", "AXSecureTextField"].contains(role)
    }

    /// One pass over the app's windows. Runs off the main thread; capped in nodes and time.
    static func sample(pid: pid_t, isBrowser: Bool) -> Set<String> {
        guard trusted else { return [] }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.4)
        // Chromium and Electron apps (Chrome, Teams, Slack) only build their web accessibility tree when asked.
        AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue)

        var windows = (copy(app, kAXWindowsAttribute) as? [AXUIElement]) ?? []
        if isBrowser {
            // Only the window showing the call, so other tabs' text never gets read.
            let callWords = ["meet", "teams", "zoom", "huddle", "webex", "call", "meeting"]
            windows = windows.filter { w in
                let t = ((copy(w, kAXTitleAttribute) as? String) ?? "").lowercased()
                return callWords.contains { t.contains($0) }
            }
        }
        var found = Set<String>()
        var queue: [(AXUIElement, Int, Bool)] = windows.prefix(4).map { ($0, 0, false) }
        var visited = 0
        let deadline = Date().addingTimeInterval(4)
        let attrs = [kAXChildrenAttribute, kAXTitleAttribute, kAXValueAttribute, kAXDescriptionAttribute, kAXRoleAttribute] as CFArray
        while !queue.isEmpty, visited < 8000, Date() < deadline {
            let (el, depth, insidePage) = queue.removeFirst()
            visited += 1
            var values: CFArray?
            guard AXUIElementCopyMultipleAttributeValues(el, attrs, [], &values) == .success,
                  let v = values as? [Any], v.count == 5 else { continue }
            let role = v[4] as? String ?? ""
            if role == (kAXMenuBarRole as String) || role == "AXTextArea" || role == "AXWebArea" && depth > 30 { continue }
            if canSample(isBrowser: isBrowser, insidePage: insidePage, role: role) {
                for text in [v[1], v[2], v[3]].compactMap({ $0 as? String }) {
                    if let n = personName(text) { found.insert(n) }
                }
            }
            if depth < 40, let kids = v[0] as? [AXUIElement] { queue.append(contentsOf: kids.map { ($0, depth + 1, insidePage || role == "AXWebArea") }) }
        }
        return found
    }

    private static func copy(_ el: AXUIElement, _ attr: String) -> AnyObject? {
        var v: CFTypeRef?
        return AXUIElementCopyAttributeValue(el, attr as CFString, &v) == .success ? v : nil
    }

    private static let uiWords: Set<String> = [
        "bold", "emoji", "huddles", "saved", "starred", "to-dos", "italic", "underline", "strikethrough",
        "mute", "unmute", "muted", "microphone", "mic", "camera", "video", "audio", "share", "sharing", "screen",
        "chat", "people", "participants", "participant", "leave", "end", "more", "reactions", "react", "raise",
        "hand", "settings", "apps", "activity", "calendar", "calls", "call", "files", "teams", "meeting", "meet",
        "zoom", "slack", "huddle", "record", "recording", "captions", "close", "join", "search", "home", "back",
        "forward", "reload", "bookmarks", "google", "chrome", "window", "help", "edit", "view", "history",
        "profiles", "tab", "new", "untitled", "notifications", "present", "presenting", "stop", "start", "copy",
        "details", "info", "options", "menu", "toolbar", "address", "grid", "gallery", "speaker", "layout",
        "full", "exit", "pin", "unpin", "remove", "invite", "add", "send", "message", "messages", "threads",
        "canvas", "later", "today", "yesterday", "you", "host", "guest", "organizer", "everyone", "waiting",
        "room", "lobby", "admit", "deny", "background", "effects", "filters", "whiteboard", "notes", "agenda",
        "connected", "connecting", "reconnecting", "unknown", "user", "users", "account", "sign", "out", "in",
        "on", "off", "the", "and", "of", "to", "for", "with", "your", "is", "are", "show", "hide", "open",
        "minimize", "zoom", "mode", "toggle", "button", "group", "list", "image", "avatar", "picture", "photo",
        "tile", "main", "content", "status", "available", "busy", "away", "offline", "online", "dnd", "inbox",
        "drafts", "direct", "channels", "channel", "workspace", "facetime", "webex", "panel", "sidebar",
        "dismiss", "ok", "cancel", "yes", "no", "allow", "learn", "keyboard", "shortcuts", "feedback", "report",
        "problem", "devices", "device", "speakers", "headphones", "noise", "suppression", "spotlight", "lock",
        "transcript", "transcription", "live", "beta", "new", "premium", "upgrade", "free", "trial", "app",
    ]

    /// A first name is enough to suppress exactly one longer owner spelling.
    /// A second possible match keeps both people visible.
    static func others(_ names: [String], owner: String, context: [String] = []) -> [String] {
        let me = owner.trimmingCharacters(in: .whitespaces).lowercased()
        let longer = Set((names + context).map { $0.lowercased() }.filter { $0.hasPrefix(me + " ") })
        let alias = !me.contains(" ") && longer.count == 1 ? longer.first : nil
        var seen = Set<String>()
        return names.filter {
            let key = $0.lowercased()
            return !key.isEmpty && key != me && key != alias && !uiWords.contains(key) && seen.insert(key).inserted
        }
    }

    static func suggestions(_ roster: [String: Int]?, owner: String, context: [String] = []) -> [String] {
        let names = (roster ?? [:]).sorted { a, b in
            a.value == b.value ? a.key < b.key : a.value > b.value
        }.compactMap { personName($0.key) }
        return others(names, owner: owner, context: context)
    }

    /// "Maya Chen", "Maya Chen (Guest)", "Theo Park, muted" -> the name; anything else -> nil.
    static func personName(_ raw: String) -> String? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard s.count >= 2, s.count <= 80, !s.contains("\n") else { return nil }
        if let comma = s.firstIndex(of: ",") { s = String(s[..<comma]) }
        if let paren = s.firstIndex(of: "(") { s = String(s[..<paren]) }
        for suffix in [" is presenting", " is speaking", " is talking", " has joined", " left the meeting", " joined"] {
            if s.lowercased().hasSuffix(suffix) { s = String(s.dropLast(suffix.count)) }
        }
        s = s.trimmingCharacters(in: .whitespaces)
        guard s.count >= 2, s.count <= 40 else { return nil }
        let tokens = s.split(separator: " ")
        guard (1...4).contains(tokens.count) else { return nil }
        for t in tokens {
            guard let first = t.first, first.isUppercase, first.isLetter else { return nil }
            guard t.allSatisfy({ $0.isLetter || "'-.".contains($0) }) else { return nil }
            if uiWords.contains(t.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ".'-"))) { return nil }
        }
        if tokens.count == 1 && s.count < 3 { return nil }
        if tokens.allSatisfy({ $0 == $0.uppercased() }) && s.count > 3 { return nil }   // "MUTE", "REC" style labels
        return s
    }
}
