import CoreAudio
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
    static func activeCallers(_ snapshot: [AudioProc] = CA.snapshot()) -> [CallCandidate] {
        let found = snapshot.filter(\.input).compactMap { CallApps.classify($0) }
        var seen = Set<String>()
        let unique = found.filter { seen.insert($0.name).inserted }
        return unique.sorted { !$0.isBrowser && $1.isBrowser }
    }
}

/// Reads Chrome tab URLs and titles (Automation permission) to name web calls.
enum BrowserTabs {
    struct Meeting { let app: String; let title: String?; var key: String? }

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
            Log.info("chrome tabs unavailable")
            return []
        }
        return result.split(separator: "\n").compactMap { line in
            let parts = line.split(separator: "\t", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2 else { return nil }
            return (String(parts[0]), String(parts[1]))
        }
    }

    /// Picks the tab most likely to be the live call. A Meet link with a meeting code beats an idle Teams tab.
    static func meeting(_ tabs: [(url: String, title: String)] = chromeTabs()) -> Meeting? {
        var best: (rank: Int, meeting: Meeting)?
        let teamsIdle = ["chat", "activity", "calendar", "teams", "files", "apps", "communities", "onedrive", "people"]
        for tab in tabs {
            func offer(_ rank: Int, _ m: Meeting) {
                guard best == nil || rank < best!.rank else { return }
                var chosen = m
                if CalendarNames.enabled, let url = URL(string: tab.url) { chosen.key = CalendarNames.key(url) }
                best = (rank, chosen)
            }
            guard let url = URL(string: tab.url), url.scheme?.lowercased() == "https",
                  let host = url.host?.lowercased() else { continue }
            let u = url.path.lowercased()
            let title = tab.title
            if host == "meet.google.com", u.range(of: #"^/[a-z]{3,4}-[a-z]{3,4}-[a-z]{3,4}"#, options: .regularExpression) != nil {
                offer(1, Meeting(app: "Google Meet", title: clean(title, strip: ["Meet - ", "Meet – ", "Google Meet"])))
            } else if (host == "zoom.us" || host.hasSuffix(".zoom.us")), u.hasPrefix("/wc") || u.hasPrefix("/j/") || host == "app.zoom.us" {
                offer(2, Meeting(app: "Zoom", title: clean(title, strip: ["- Zoom", "Zoom"])))
            } else if ["teams.microsoft.com", "teams.live.com", "teams.cloud.microsoft"].contains(host) {
                let t = clean(title, strip: ["| Microsoft Teams", "Microsoft Teams"])
                let first = (t ?? "").lowercased().components(separatedBy: CharacterSet(charactersIn: " |")).first ?? ""
                let looksLikeCall = t != nil && !teamsIdle.contains(first)
                offer(looksLikeCall ? 3 : 5, Meeting(app: "Teams", title: looksLikeCall ? t : nil))
            } else if host == "app.slack.com" && title.lowercased().contains("huddle") {
                offer(4, Meeting(app: "Slack", title: clean(title, strip: ["- Slack"])))
            } else if host == "webex.com" || host.hasSuffix(".webex.com") {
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

/// Output activity alone is ambiguous (music, alerts, video). Look only for controls
/// that belong to a joined meeting. Never retain titles, tab URLs or participant text.
enum MeetingControls {
    static func joined(_ text: String, browser: Bool) -> Bool {
        let t = text.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        return ["leave call", "end call", "leave meeting", "end meeting", "leave huddle",
                "end huddle", "hang up", "disconnect from voice"].contains {
            t == $0 || t.hasPrefix($0 + " (") || t.hasPrefix($0 + ",") || t.hasPrefix($0 + " ⌘")
        } || (!browser && ["leave", "hangup"].contains(t))
    }

    struct State {
        var live = false
        var sharing = false

        mutating func inspect(_ text: String, browser: Bool) {
            let t = text.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
            if ["stop sharing", "stop share", "stop presenting", "stop screen sharing"].contains(where: t.hasPrefix) {
                sharing = true
            }
            if MeetingControls.joined(text, browser: browser) { live = true }
        }
    }

    static func scan(pid: pid_t, browser: Bool, prepare: Bool) -> State {
        var result = State()
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.12)
        if prepare {
            AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        }
        func value(_ node: AXUIElement, _ attr: String) -> AnyObject? {
            var result: CFTypeRef?
            guard AXUIElementCopyAttributeValue(node, attr as CFString, &result) == .success else { return nil }
            return result
        }
        let deadline = Date().addingTimeInterval(0.8)
        var stack = (value(app, kAXWindowsAttribute) as? [AXUIElement] ?? []).filter { window in
            guard browser else { return true }
            let title = (value(window, kAXTitleAttribute) as? String ?? "").lowercased()
            return ["meet", "zoom", "teams", "huddle", "webex", "sharing"].contains(where: title.contains)
        }.reversed().map { $0 }
        var remaining = 3000
        while let node = stack.popLast(), remaining > 0, Date() < deadline {
            remaining -= 1
            let role = value(node, kAXRoleAttribute) as? String
            if role == kAXButtonRole || role == "AXMenuButton" {
                for attr in [kAXTitleAttribute, kAXDescriptionAttribute, kAXHelpAttribute] {
                    if let s = value(node, attr) as? String { result.inspect(s, browser: browser) }
                    if result.live && result.sharing { return result }
                }
            } else if role != "AXTextArea", role != "AXTextField",
                      let children = value(node, kAXChildrenAttribute) as? [AXUIElement] {
                stack.append(contentsOf: children.prefix(remaining))
            }
        }
        return result
    }
}

/// Core Audio remains the cheap two-second signal. A fully muted join
/// without any I/O gets a fallback sweep once a minute.
struct ScanSchedule {
    enum Scope: Equatable {
        case all
        case only(Set<String>)

        func includes(_ name: String) -> Bool {
            switch self {
            case .all: return true
            case .only(let names): return names.contains(name)
            }
        }
    }
    private var nextSweep = Date.distantPast

    mutating func due(now: Date, active: Set<String>, recording: String?, question: Bool) -> Scope? {
        if question || now >= nextSweep {
            nextSweep = now.addingTimeInterval(60)
            return .all
        }
        var names = active
        if let recording { names.insert(recording) }
        return names.isEmpty ? nil : .only(names)
    }
}

/// A targeted scan cannot say whether a different, silent call ended.
/// Only fresh matches count as evidence. Older matches can suppress a
/// repeat question until the next sweep checks that app again.
struct MeetingCache {
    private var matches: [(caller: CallCandidate, checked: Date)] = []
    var hasMatch: Bool { !matches.isEmpty }

    mutating func update(_ scope: ScanSchedule.Scope, found: [CallCandidate], now: Date) {
        matches.removeAll { scope.includes($0.caller.name) }
        matches += found.map { ($0, now) }
    }

    func recent(_ now: Date) -> [CallCandidate] {
        matches.compactMap { now.timeIntervalSince($0.checked) < 12 ? $0.caller : nil }
    }
}

/// Main-queue snapshot. Slow Accessibility clients cannot block capture or Stop.
final class CallMonitor {
    private var checking = false
    private var schedule = ScanSchedule()
    private var prepared = Set<pid_t>()
    private var sharing = false
    private(set) var lastSweep = Date.distantPast
    // Before presenting either question, first check for screen-share controls.
    var hidePanels: Bool { sharing || (Participants.trusted && Date().timeIntervalSince(lastSweep) > 8) }
    private var controls = MeetingCache()
    var lastScanFoundCall: Bool { controls.hasMatch }
    private(set) var audio: [AudioProc] = []

    static func combine(inputs: [CallCandidate], joined: [CallCandidate]) -> [CallCandidate] {
        var seen = Set<String>()
        return (joined + inputs).filter { seen.insert($0.name).inserted }
    }

    func poll(recording: String? = nil, question: Bool = false) -> [CallCandidate] {
        audio = CA.snapshot()
        let inputs = CallDetector.activeCallers(audio)
        guard Participants.trusted else { sharing = false; controls = MeetingCache(); return inputs }
        let now = Date()
        let active = Set(audio.filter { $0.input || $0.output }.compactMap { CallApps.classify($0)?.name })
        if !checking, let scope = schedule.due(now: now, active: active, recording: recording, question: question) {
            let running = NSWorkspace.shared.runningApplications
            prepared.formIntersection(running.map(\.processIdentifier))
            let apps = running.compactMap { app -> (pid_t, CallCandidate, Bool)? in
                guard app.activationPolicy == .regular, let id = app.bundleIdentifier,
                      let c = CallApps.classify(AudioProc(object: 0, pid: app.processIdentifier,
                                                         bundleID: id, input: false, output: false)),
                      scope.includes(c.name) else { return nil }
                let pid = app.processIdentifier
                return (pid, c, prepared.insert(pid).inserted)
            }
            checking = true
            DispatchQueue.global(qos: .utility).async {
                let states = apps.map { pid, c, prepare in
                    (c, MeetingControls.scan(pid: pid, browser: c.isBrowser, prepare: prepare))
                }
                let found = states.compactMap { c, state in state.live ? c : nil }
                let sharing = states.contains { $0.1.sharing }
                DispatchQueue.main.async {
                    self.controls.update(scope, found: found, now: Date())
                    if scope == .all {
                        self.lastSweep = now
                        self.sharing = sharing
                    } else if sharing { self.sharing = true }
                    self.checking = false
                }
            }
        }
        return Self.combine(inputs: inputs, joined: controls.recent(now))
    }
}

/// A browser or native call can have several audio helpers. Never infer
/// sound from an output flag or the mixed track. Another player could
/// start and stop between polls without ever appearing in a snapshot.
struct CallerPlayback {
    let objects: [AudioObjectID]
    let playing: Bool

    init(_ snapshot: [AudioProc], caller: String?) {
        let matches = snapshot.filter { caller != nil && CallApps.classify($0)?.name == caller }
        objects = matches.map(\.object).sorted()
        playing = matches.contains(where: \.output)
    }
}
