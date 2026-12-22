import AppKit

/// One observer owns the whole call, including across quits and relaunches of the recorder.
/// A brief mic dropout resets the initial hold but does not count as another call.
struct ReminderGate {
    private var since: Date?
    private var quietSince: Date?
    var notified = false

    mutating func check(now: Date, caller: CallCandidate?, recorderRunning: Bool, autoRecord: Bool,
                        recording: Bool, paused: Bool, hold: Double, grace: Double) -> Bool {
        guard caller != nil else {
            since = nil
            if quietSince == nil { quietSince = now }
            if now.timeIntervalSince(quietSince!) >= grace { notified = false }
            return false
        }
        quietSince = nil
        if since == nil { since = now }
        guard !notified, !paused, !recording, !recorderRunning || !autoRecord,
              now.timeIntervalSince(since!) >= hold else { return false }
        notified = true
        return true
    }
}

/// The distributed notification is only a wake-up. A recorder still starting can
/// consume the same request once its controller is ready. Never target a later launch.
struct SettingsReopen {
    static let wake = Notification.Name("Earshot.showSettings")
    private let key = "pendingSettingsReopen"
    let defaults: UserDefaults

    func send(to pid: pid_t, from sender: pid_t, now: Date = Date()) {
        defaults.set(["target": pid, "sender": sender, "sent": now], forKey: key)
        defaults.synchronize()
    }

    func forward(to app: NSRunningApplication) {
        send(to: app.processIdentifier, from: getpid())
        DistributedNotificationCenter.default().postNotificationName(Self.wake, object: nil,
                                                                      userInfo: nil, deliverImmediately: true)
    }

    func take(for pid: pid_t, now: Date = Date()) -> pid_t? {
        guard let request = defaults.dictionary(forKey: key),
              let sent = request["sent"] as? Date else { return nil }
        guard (0...10).contains(now.timeIntervalSince(sent)) else {
            defaults.removeObject(forKey: key)
            return nil
        }
        guard request["target"] as? pid_t == pid else { return nil }
        defaults.removeObject(forKey: key)
        return request["sender"] as? pid_t
    }
}

enum ReminderAgent {
    static let argument = "--reminder-only"
    static var isObserver: Bool { CommandLine.arguments.contains(argument) }
    static var label: String { (Bundle.main.bundleIdentifier ?? "Earshot") + ".reminder" }
    static var plist: URL { LoginAgent.plistURL.deletingLastPathComponent().appendingPathComponent(label + ".plist") }
    static var job: String { "\(LoginAgent.domain)/\(label)" }

    static func configure(_ on: Bool) {
        let loaded = LoginAgent.launchctl(["print", job]) == 0
        do {
            if !on {
                // Keep the latch across a quick off/on during the same call.
                if loaded { Settings.d.set(Date(), forKey: "reminderDisabledAt") }
                if loaded { LoginAgent.launchctl(["bootout", job]) }
                if FileManager.default.fileExists(atPath: plist.path) { try FileManager.default.removeItem(at: plist) }
                Notify.clearReminder()
                return
            }
            guard let path = LoginAgent.launchBundle.executablePath, let id = Bundle.main.bundleIdentifier else { return }
            let data = try PropertyListSerialization.data(fromPropertyList: [
                "Label": label, "ProgramArguments": [path, argument], "AssociatedBundleIdentifiers": [id],
                "KeepAlive": true, "ProcessType": "Background", "LimitLoadToSessionType": "Aqua",
            ] as [String: Any], format: .xml, options: 0)
            if (try? Data(contentsOf: plist)) != data {
                try FileManager.default.createDirectory(at: plist.deletingLastPathComponent(), withIntermediateDirectories: true)
                try data.write(to: plist, options: .atomic)
                if loaded { LoginAgent.launchctl(["bootout", job]) }
            } else if loaded { return }
            let status = LoginAgent.launchctl(["bootstrap", LoginAgent.domain, plist.path])
            if status != 0 { Log.info("reminder agent bootstrap failed: \(status)") }
        } catch { Log.info("reminder agent setup failed: code \((error as NSError).code)") }
    }

    static var recorder: NSRunningApplication? {
        ProcessRole.recorder.otherApplication
    }

    /// A reopen can reach the helper before LaunchServices has finished
    /// activating it. Yield after the event, once the recorder can accept focus.
    static func reopen() {
        let target = recorder
        if target == nil { openRecorder() }
        forwardReopen(to: target, until: ProcessInfo.processInfo.systemUptime + 10)
    }

    private static func forwardReopen(to target: NSRunningApplication?, until deadline: TimeInterval) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
            restoreAccessoryPolicy()
            guard ProcessInfo.processInfo.systemUptime < deadline else { return }
            let app = recorder
            if let target, target != app || target.isTerminated { return }
            guard let app else {
                forwardReopen(to: nil, until: deadline)
                return
            }
            NSApp.yieldActivation(to: app)
            SettingsReopen(defaults: Settings.d).forward(to: app)
        }
    }

    static func restoreAccessoryPolicy() {
        if NSApp.activationPolicy() != .accessory { NSApp.setActivationPolicy(.accessory) }
    }

    /// Only in response to the person opening Earshot or choosing a notification action.
    static func openRecorder() {
        guard isObserver, recorder == nil else { return }
        if LoginAgent.enabled, LoginAgent.launchctl(["kickstart", "\(LoginAgent.domain)/\(LoginAgent.label)"]) == 0 { return }
        let config = NSWorkspace.OpenConfiguration()
        config.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: LoginAgent.launchBundle.bundleURL, configuration: config)
    }

    /// Never runs onboarding, opens a track, reads window titles or asks for any permission.
    static func observe() {
        if let disabled = Settings.d.object(forKey: "reminderDisabledAt") as? Date {
            if Date().timeIntervalSince(disabled) >= Settings.endGraceSeconds { Settings.d.removeObject(forKey: "reminderSent") }
            Settings.d.removeObject(forKey: "reminderDisabledAt")
        }
        var gate = ReminderGate(notified: Settings.d.bool(forKey: "reminderSent"))
        var visible = gate.notified
        let timer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { _ in
            restoreAccessoryPolicy()   // also catch a late promotion by LaunchServices
            guard Settings.reminders, Settings.mode != .manual else {
                if visible { Notify.clearReminder(); visible = false }
                return
            }
            let app = recorder
            // A running recorder owns all three modes.
            // No second Core Audio poll during normal use. After a banner we track the end of
            // this call even if the user just switched recording back on.
            if app != nil, !gate.notified { gate = ReminderGate(); return }
            let caller = CallDetector.activeCallers().first
            let now = Date()
            let recording = app.map { Int($0.processIdentifier) == Settings.d.integer(forKey: "recordingPID") } ?? false
            let paused = (Settings.pausedUntil ?? .distantPast) > now
            let wasSent = gate.notified
            let send = gate.check(now: now, caller: caller, recorderRunning: app != nil, autoRecord: true,
                                  recording: recording, paused: paused, hold: Settings.startHoldSeconds, grace: Settings.endGraceSeconds)
            if wasSent != gate.notified { Settings.d.set(gate.notified, forKey: "reminderSent") }
            if send, let caller { Notify.shared.recordingOff(app: caller.name); visible = true }
            if visible && (!gate.notified || recording || paused || app != nil) {
                Notify.clearReminder()
                visible = false
            }
        }
        timer.tolerance = 0.75
    }
}
