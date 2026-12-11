import AppKit
import Foundation

/// An app that is holding the mic and looks like a call.
struct CallCandidate {
    let name: String       // "Teams", "Slack", "Chrome"
    let bundleID: String
    let isBrowser: Bool
}

enum CallApps {
    /// Native call apps, matched by bundle ID prefix (helpers included).
    static let native: [(prefix: String, name: String)] = [
        ("com.microsoft.teams", "Teams"),
        ("com.tinyspeck.slackmacgap", "Slack"),
        ("us.zoom.xos", "Zoom"),
        ("com.apple.FaceTime", "FaceTime"),
        ("com.cisco.webex", "Webex"),
        ("com.webex", "Webex"),
        ("com.hnc.Discord", "Discord"),
        ("com.ringcentral", "RingCentral"),
        ("com.skype", "Skype"),
        ("net.whatsapp.WhatsApp", "WhatsApp"),
        ("desktop.WhatsApp", "WhatsApp"),
        ("ru.keepcoder.Telegram", "Telegram"),
    ]

    /// Browsers: a browser holding the mic is almost always a web call (Meet, Teams web, Zoom web).
    static let browsers: [(prefix: String, name: String)] = [
        ("com.google.Chrome", "Chrome"),
        ("company.thebrowser", "Arc"),
        ("com.microsoft.edgemac", "Edge"),
        ("org.mozilla.firefox", "Firefox"),
        ("com.brave.Browser", "Brave"),
        ("com.operasoftware", "Opera"),
        ("com.vivaldi", "Vivaldi"),
        ("app.zen-browser", "Zen"),
        ("com.openai.atlas", "Atlas"),
        ("ai.perplexity.comet", "Comet"),
        ("com.apple.Safari", "Safari"),
    ]

    static func classify(_ proc: AudioProc) -> CallCandidate? {
        let bundleID = proc.bundleID
        if bundleID.isEmpty || proc.pid == getpid() { return nil }
        // Extra apps to treat as calls: `defaults write com.samgray.earshot extraCallApps -array <bundle prefix>`
        if let extra = Settings.d.stringArray(forKey: "extraCallApps"), extra.contains(where: { bundleID.hasPrefix($0) }) {
            return CallCandidate(name: "Call", bundleID: bundleID, isBrowser: false)
        }
        if let n = native.first(where: { bundleID.hasPrefix($0.prefix) }) {
            return CallCandidate(name: n.name, bundleID: bundleID, isBrowser: false)
        }
        if let b = browsers.first(where: { bundleID.hasPrefix($0.prefix) }) {
            return CallCandidate(name: b.name, bundleID: bundleID, isBrowser: true)
        }
        // Safari's audio runs in a shared WebKit process; count it only while Safari is open.
        if bundleID.hasPrefix("com.apple.WebKit"),
           !NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.Safari").isEmpty {
            return CallCandidate(name: "Safari", bundleID: bundleID, isBrowser: true)
        }
        return nil   // dictation apps (Handy, Superwhisper, Siri) and everything else are ignored
    }
}

enum CallDetector {
    /// Call apps currently holding the mic, native apps first.
    static func activeCallers() -> [CallCandidate] {
        let found = CA.snapshot().filter(\.input).compactMap { CallApps.classify($0) }
        var seen = Set<String>()
        let unique = found.filter { seen.insert($0.name).inserted }
        return unique.sorted { !$0.isBrowser && $1.isBrowser }
    }
}

/// Reads Chrome tab URLs and titles (Automation permission) to name web calls.
enum BrowserTabs {
    struct Meeting { let app: String; let title: String? }

    static func chromeTabs() -> [(url: String, title: String)] {
        guard !NSRunningApplication.runningApplications(withBundleIdentifier: "com.google.Chrome").isEmpty else { return [] }
        // Runs on main, so a busy or hung Chrome must not stall Earshot: each Apple event gives up after 5 s
        // (the default is 2 minutes). Recording has already started by the time this runs.
        let src = """
        with timeout of 5 seconds
        tell application id "com.google.Chrome"
            set out to ""
            repeat with w in windows
                repeat with t in tabs of w
                    set out to out & (URL of t) & (ASCII character 9) & (title of t) & (ASCII character 10)
                end repeat
            end repeat
            return out
        end tell
        end timeout
        """
        var err: NSDictionary?
        guard let result = NSAppleScript(source: src)?.executeAndReturnError(&err).stringValue else {
            if let err { Log.info("chrome tabs unavailable: \(err[NSAppleScript.errorMessage] ?? err)") }
            return []
        }
        return result.split(separator: "\n").compactMap { line in
            let parts = line.split(separator: "\t", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2 else { return nil }
            return (String(parts[0]), String(parts[1]))
        }
    }

    /// Picks the tab most likely to be the live call. A Meet link with a meeting code beats an idle Teams tab.
    static func meeting() -> Meeting? {
        var best: (rank: Int, meeting: Meeting)?
        func offer(_ rank: Int, _ m: Meeting) { if best == nil || rank < best!.rank { best = (rank, m) } }
        let teamsIdle = ["chat", "activity", "calendar", "teams", "files", "apps", "communities", "onedrive", "people"]
        for tab in chromeTabs() {
            let u = tab.url.lowercased()
            let title = tab.title
            if u.range(of: #"meet\.google\.com/[a-z]{3,4}-[a-z]{3,4}-[a-z]{3,4}"#, options: .regularExpression) != nil {
                offer(1, Meeting(app: "Google Meet", title: clean(title, strip: ["Meet - ", "Meet – ", "Google Meet"])))
            } else if u.contains("zoom.us/wc") || u.contains("zoom.us/j/") || u.contains("app.zoom.us") {
                offer(2, Meeting(app: "Zoom", title: clean(title, strip: ["- Zoom", "Zoom"])))
            } else if u.contains("teams.microsoft.com") || u.contains("teams.live.com") || u.contains("teams.cloud.microsoft") {
                let t = clean(title, strip: ["| Microsoft Teams", "Microsoft Teams"])
                let first = (t ?? "").lowercased().components(separatedBy: CharacterSet(charactersIn: " |")).first ?? ""
                let looksLikeCall = t != nil && !teamsIdle.contains(first)
                offer(looksLikeCall ? 3 : 5, Meeting(app: "Teams", title: looksLikeCall ? t : nil))
            } else if u.contains("app.slack.com") && title.lowercased().contains("huddle") {
                offer(4, Meeting(app: "Slack", title: clean(title, strip: ["- Slack"])))
            } else if u.contains("webex.com") {
                offer(4, Meeting(app: "Webex", title: clean(title, strip: ["Webex"])))
            }
        }
        return best?.meeting
    }

    private static func clean(_ title: String, strip: [String]) -> String? {
        var t = title
        for s in strip { t = t.replacingOccurrences(of: s, with: "") }
        t = t.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "-–|·")))
        // Drop bare meeting codes like "abc-defg-hij" and generic titles
        if t.isEmpty || t.range(of: #"^[a-z]{3,4}-[a-z]{3,4}-[a-z]{3,4}$"#, options: .regularExpression) != nil
            || ["meet", "meeting", "meeting now", "calendar", "chat", "activity", "call", "huddle"].contains(t.lowercased()) {
            return nil
        }
        return t
    }
}
