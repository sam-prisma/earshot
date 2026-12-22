import AppKit
import FluidAudio
import ServiceManagement

@main
enum EarshotMain {
    static func main() {
        umask(0o077)
        if CommandLine.arguments.dropFirst().first == "--authorize-page" {
            PagePermission.respond(CommandLine.arguments)
        }
        if CommandLine.arguments.contains("--update-idle") {
            exit(ProcessRole.recorder.otherPID == nil && CallDetector.activeCallers().isEmpty ? 0 : 1)
        }
        let observer = ReminderAgent.isObserver
        if !isUtility {
            let role = observer ? ProcessRole.reminder : ProcessRole.recorder
            do {
                guard try role.claim(wait: LoginAgent.launchedByAgent ? 5 : 0.5) else {
                    // LaunchServices may start a fresh copy instead of sending a reopen event.
                    if !observer, !LoginAgent.launchedByAgent, let recorder = role.otherApplication {
                        SettingsReopen(defaults: Settings.d).forward(to: recorder)
                    }
                    Log.info(observer ? "another reminder is running, quitting" : "another Earshot is running, quitting")
                    Log.flush()
                    exit(0)
                }
            } catch {
                Log.info("cannot claim process role: code \((error as NSError).code)")
                Log.flush()
                exit(1)
            }
        }
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        applyDockPreference()
        if !observer { app.mainMenu = mainMenu() }
        if !isUtility { Notify.shared.installDelegate() }
        app.run()
    }

    static let isUtility = ["--selftest", "--holdmic", "--process", "--shoot-settings", "--learn-voice", "--transcribe"]
        .contains { CommandLine.arguments.contains($0) }

    static func applyDockPreference() {
        let show = !ReminderAgent.isObserver && !isUtility && Settings.showInDock
        let policy: NSApplication.ActivationPolicy = show ? .regular : .accessory
        if NSApp.activationPolicy() != policy { NSApp.setActivationPolicy(policy) }
    }

    /// Minimal app menu so the menu bar reads "Earshot" when the app is active.
    static func mainMenu() -> NSMenu {
        let main = NSMenu()
        let appItem = NSMenuItem()
        main.addItem(appItem)
        let m = NSMenu(title: "Earshot")
        m.addItem(withTitle: "About Earshot", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        m.addItem(.separator())
        m.addItem(withTitle: "Hide Earshot", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        m.addItem(withTitle: "Quit Earshot", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = m
        return main
    }
}

/// Launch at login is a user launch agent in ~/Library/LaunchAgents (since v0.4): launchd relaunches Earshot
/// after a crash or kill, while a deliberate quit exits 0 and stays quit (KeepAlive SuccessfulExit = false).
/// Not SMAppService.agent: that pins the binary's code hash at registration, so every rebuild failed with EX_CONFIG.
enum LoginAgent {
    static let label = "com.samgray.earshot.keepalive"
    static var plistURL: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/LaunchAgents/\(label).plist")
    }
    static var domain: String { "gui/\(getuid())" }
    static var launchedByAgent: Bool { ProcessInfo.processInfo.environment["XPC_SERVICE_NAME"] == label }
    static var loaded: Bool { launchctl(["print", "\(domain)/\(label)"]) == 0 }
    static var enabled: Bool { FileManager.default.fileExists(atPath: plistURL.path) && loaded }

    /// Opening a spare build must not redirect login or reminders to a disposable
    /// copy. Preserve a relocated installation until its executable disappears.
    static func preferredBundle(current: Bundle, installed: [URL], registration: Data?) -> Bundle {
        func valid(_ url: URL) -> Bundle? {
            guard let app = Bundle(url: url), app.bundleIdentifier == current.bundleIdentifier,
                  let path = app.executablePath, FileManager.default.isExecutableFile(atPath: path) else { return nil }
            return app
        }
        for url in installed { if let app = valid(url) { return app } }
        if let registration,
           let plist = try? PropertyListSerialization.propertyList(from: registration, format: nil) as? [String: Any],
           let path = (plist["ProgramArguments"] as? [String])?.first {
            let url = URL(fileURLWithPath: path).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            if let app = valid(url), app.executablePath == path { return app }
        }
        return current
    }

    static var launchBundle: Bundle {
        let system = URL(fileURLWithPath: "/Applications/Earshot.app")
        let user = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications/Earshot.app")
        return preferredBundle(current: .main, installed: [system, user], registration: try? Data(contentsOf: plistURL))
    }

    static var desiredPlist: Data {
        let dict: [String: Any] = [
            "Label": label,
            "ProgramArguments": [launchBundle.executablePath ?? ""],
            "AssociatedBundleIdentifiers": [Bundle.main.bundleIdentifier ?? "com.samgray.earshot"],
            "RunAtLoad": true,
            "KeepAlive": ["SuccessfulExit": false],
            "ThrottleInterval": 10,
            "ProcessType": "Interactive",
            "LimitLoadToSessionType": "Aqua",
        ]
        return (try? PropertyListSerialization.data(fromPropertyList: dict, format: .xml, options: 0)) ?? Data()
    }

    /// True when the agent file is missing, points at another copy of the app, or isn't loaded.
    static var needsRepair: Bool { (try? Data(contentsOf: plistURL)) != desiredPlist || !loaded }

    @discardableResult
    static func launchctl(_ args: [String]) -> Int32 {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        p.arguments = args
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return -1 }
        p.waitUntilExit()
        return p.terminationStatus
    }

    /// Writes and loads the agent. Only from a plain copy: reloading stops the agent's process.
    /// Loading starts the agent's copy right away (RunAtLoad); the caller hands off to it.
    static func repair() {
        cleanUpOldRegistrations()
        try? FileManager.default.createDirectory(at: plistURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        do { try desiredPlist.write(to: plistURL, options: .atomic) } catch { Log.info("launch agent write failed: code \((error as NSError).code)") }
        // Running as the agent's own copy: the job is loaded already, and unloading it would stop us.
        if launchedByAgent, loaded { Log.info("launch agent file rewritten"); return }
        if loaded { launchctl(["bootout", "\(domain)/\(label)"]) }
        let st = launchctl(["bootstrap", domain, plistURL.path])
        Log.info("launch agent loaded: \(enabled ? "yes" : "no (bootstrap \(st))")")
        // If launchd won't run it, keep the plain login item so Earshot still starts at login.
        let main = SMAppService.mainApp
        if enabled, main.status == .enabled { try? main.unregister() }
        if !enabled, launchBundle.bundleURL == Bundle.main.bundleURL, main.status != .enabled { try? main.register() }
    }

    static func set(_ on: Bool) {
        if on {
            repair()
        } else {
            // Unloading stops the agent's process (us). Come back as a plain app once it's gone.
            if launchedByAgent { relaunch(after: "while /bin/kill -0 \(getpid()) 2>/dev/null; do sleep 0.2; done; /usr/bin/open -g -n \"$0\" --args --no-handoff") }
            try? FileManager.default.removeItem(at: plistURL)
            if SMAppService.mainApp.status == .enabled { try? SMAppService.mainApp.unregister() }
            if loaded { launchctl(["bootout", "\(domain)/\(label)"]) }
        }
        Log.info("launch agent: \(statusText)")
    }

    /// v0.3 used a plain login item and an early v0.4 build an SMAppService agent. Remove both.
    static func cleanUpOldRegistrations() {
        let old = SMAppService.agent(plistName: "com.samgray.earshot.agent.plist")
        if old.status != .notRegistered, old.status != .notFound {
            do { try old.unregister(); Log.info("removed the old SMAppService agent") } catch { Log.info("old agent unregister failed: code \((error as NSError).code)") }
        }
    }

    static var statusText: String {
        enabled ? "enabled" : (FileManager.default.fileExists(atPath: plistURL.path) ? "file present but not loaded" : "off")
    }

    /// Runs a shell line that outlives this process; $0 is the app bundle path.
    static func relaunch(after line: String) {
        let sh = Process()
        sh.executableURL = URL(fileURLWithPath: "/bin/sh")
        sh.arguments = ["-c", line, launchBundle.bundlePath]
        try? sh.run()
    }

    /// Opened from the Dock or Finder while the agent is set up: let launchd run Earshot instead, so a crash
    /// later is relaunched. Falls back to a plain launch if launchd can't start it.
    /// Returns without handing off if it already tried in the last minute (loop breaker).
    static func handOff() {
        let last = Settings.d.double(forKey: "lastHandoff")
        let now = Date().timeIntervalSince1970
        if now - last < 60 {
            Log.info("hand-off to the launch agent already tried \(Int(now - last))s ago, running as a plain app")
            return
        }
        Settings.d.set(now, forKey: "lastHandoff")
        Settings.d.synchronize()
        Log.info("opened outside launchd (XPC_SERVICE_NAME=\(ProcessInfo.processInfo.environment["XPC_SERVICE_NAME"] ?? "-")), handing off to the launch agent")
        // Kickstart's exit code doesn't prove a copy came up, so check for one afterwards.
        relaunch(after: "while /bin/kill -0 \(getpid()) 2>/dev/null; do sleep 0.2; done; /bin/launchctl kickstart \(domain)/\(label); sleep 4; /bin/launchctl print \(domain)/\(label) | /usr/bin/grep -q '^[[:space:]]*pid = [0-9]' || /usr/bin/open -g -n \"$0\" --args --no-handoff")
        Log.flush()
        exit(0)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var controller: AppController?
    private var termSource: DispatchSourceSignal?
    private var systemPoweringOff = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        Settings.registerDefaults()
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.willPowerOffNotification, object: nil, queue: .main) { [weak self] _ in
            self?.systemPoweringOff = true
        }
        if ReminderAgent.isObserver {
            ReminderAgent.observe()
            return
        }
        if CommandLine.arguments.contains("--selftest") {
            Task {
                await SelfTest.run()
                NSApp.terminate(nil)
            }
            return
        }
        if let i = CommandLine.arguments.firstIndex(of: "--process"), let path = CommandLine.arguments.dropFirst(i + 1).first {
            // Test helper: run the pipeline on one session folder (use with --root on a copy), then quit.
            Task {
                Log.info("processing a recording")
                await Pipeline.shared.enqueue(URL(fileURLWithPath: path)).value
                NSApp.terminate(nil)
            }
            return
        }
        if let i = CommandLine.arguments.firstIndex(of: "--transcribe"), CommandLine.arguments.count > i + 2 {
            // Test helper: --transcribe <audio> <out.txt> [<call track for echo cancelling>], then quit.
            let a = CommandLine.arguments
            Task {
                do {
                    var samples = try AudioConverter().resampleAudioFile(URL(fileURLWithPath: a[i + 1]))
                    var cleaned: EchoCanceller.Result?
                    if a.count > i + 3, let ref = try? AudioConverter().resampleAudioFile(URL(fileURLWithPath: a[i + 3])),
                       let r = EchoCanceller.clean(mic: samples, call: ref) {
                        Log.info("transcribe: \(r.summary)")
                        samples = r.samples
                        cleaned = r
                    }
                    let t0 = Date()
                    var (segs, words) = try await Transcriber.transcribeWithWords(samples: samples, speaker: "x")
                    if let r = cleaned {
                        let kept = EchoCanceller.dropResidue(words, in: r)
                        Log.info("transcribe: \(words.count - kept.count) faint echo words dropped")
                        words = kept
                        segs = Transcriber.segments(words, speaker: "x")
                    }
                    let text = segs.map { String(format: "[%7.2f] %@", $0.start, $0.text) }.joined(separator: "\n")
                    try text.write(toFile: a[i + 2], atomically: true, encoding: .utf8)
                    Log.info(String(format: "transcribe: %d segments in %.1fs", segs.count, Date().timeIntervalSince(t0)))
                } catch { Log.info("transcribe failed: code \((error as NSError).code)") }
                NSApp.terminate(nil)
            }
            return
        }
        if let i = CommandLine.arguments.firstIndex(of: "--shoot-settings"), let out = CommandLine.arguments.dropFirst(i + 1).first {
            // Test helper: render each Settings pane to a PNG in a folder (use with --root on a copy), then quit.
            Task { @MainActor in
                await SettingsWindow.shared.shootAll(to: URL(fileURLWithPath: out))
                NSApp.terminate(nil)
            }
            return
        }
        if let i = CommandLine.arguments.firstIndex(of: "--learn-voice"), let path = CommandLine.arguments.dropFirst(i + 1).first {
            // Test helper: Learn My Voice from an audio file instead of the mic (use with --root), then quit.
            Task {
                do { _ = try await Voiceprint.learn(from: URL(fileURLWithPath: path)) } catch { Log.info("learn-voice failed: code \((error as NSError).code)") }
                NSApp.terminate(nil)
            }
            return
        }
        if let i = CommandLine.arguments.firstIndex(of: "--holdmic") {
            // Test helper: hold the mic like a call app, then quit.
            let secs = Double(CommandLine.arguments.dropFirst(i + 1).first ?? "") ?? 30
            let mic = MicCapture { _, _ in }
            try? mic.start()
            Log.info("holdmic: holding the mic for \(Int(secs))s")
            DispatchQueue.main.asyncAfter(deadline: .now() + secs) { mic.stop(); NSApp.terminate(nil) }
            return
        }
        guard !EarshotMain.isUtility else { exit(1) }   // malformed utility arguments must not start a recorder
        if LoginAgent.launchedByAgent {
            Settings.d.removeObject(forKey: "lastHandoff")   // the hand-off worked; allow the next one
        } else if Settings.launchAtLogin, LoginAgent.needsRepair {
            LoginAgent.repair()
            Settings.d.removeObject(forKey: "lastHandoff")
        }
        if LoginAgent.enabled, !LoginAgent.launchedByAgent, !CommandLine.arguments.contains("--no-handoff") {
            LoginAgent.handOff()
        }
        startApp()
    }

    private func startApp() {

        // SIGTERM (pkill, build.sh --install, launchd at logout) skips applicationWillTerminate. Close cleanly anyway.
        signal(SIGTERM, SIG_IGN)
        let src = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        src.setEventHandler { [weak self] in
            self?.controller?.shutdown()
            Log.info("quit: SIGTERM")
            Log.flush()
            exit(0)
        }
        src.resume()
        termSource = src
        Log.info("process: XPC_SERVICE_NAME=\(ProcessInfo.processInfo.environment["XPC_SERVICE_NAME"] ?? "-")")

        controller = AppController()
        controller?.start()
        DistributedNotificationCenter.default().addObserver(forName: SettingsReopen.wake, object: nil, queue: .main) { [weak self] _ in
            self?.controller?.checkReopen()
        }
        controller?.checkReopen()
    }

    /// Cmd+Q (easy to hit after a Dock click makes Earshot frontmost) and Dock > Quit ask first, since a quit
    /// Earshot records nothing. Logout, restart and shutdown, and Quit from Earshot's own menu, don't ask.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let event = NSAppleEventManager.shared().currentAppleEvent
        // Never redirect system termination, including logout, shutdown and updates.
        if systemPoweringOff || event?.attributeDescriptor(forKeyword: AEKeyword(kAEQuitReason)) != nil {
            return .terminateNow
        }
        if ReminderAgent.isObserver, event?.eventClass == kCoreEventClass, event?.eventID == kAEQuitApplication,
           let recorder = ReminderAgent.recorder {
            // An ordinary Quit addressed to the bundle can reach the helper too.
            // Keep it running and let the recorder handle confirmation and cleanup.
            sender.yieldActivation(to: recorder)
            if recorder.terminate() { return .terminateCancel }
        }
        guard let controller, Settings.confirmQuit, !controller.quitFromMenu else { return .terminateNow }
        let alert = Self.quitAlert()
        NSApp.activate()
        switch alert.runModal() {
        case .alertSecondButtonReturn:
            controller.pauseForAnHour()
            return .terminateCancel
        case .alertThirdButtonReturn:
            return .terminateNow
        default:
            return .terminateCancel
        }
    }

    static func quitAlert() -> NSAlert {
        let alert = NSAlert()
        alert.messageText = "Quit Earshot?"
        alert.informativeText = "Calls won't be recorded until you open Earshot again. To stop for a while, pause instead."
        let cancel = alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Pause for 1 Hour")
        alert.addButton(withTitle: "Quit")
        // AppKit otherwise assigns Escape to Cancel and leaves Return without a default.
        cancel.keyEquivalent = "\r"
        return alert
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        // LaunchServices can promote either process when opening the bundle.
        EarshotMain.applyDockPreference()
    }

    /// LaunchServices can send a Dock, Finder or Spotlight reopen to either copy.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if ReminderAgent.isObserver {
            ReminderAgent.reopen()
        } else if let controller {
            controller.showSettings()
        } else if !EarshotMain.isUtility {
            SettingsReopen(defaults: Settings.d).send(to: getpid(), from: getpid())
        }
        return false
    }

    func applicationWillTerminate(_ notification: Notification) {
        guard let controller else { return }
        controller.shutdown()
        Log.info("quit: \(controller.quitFromMenu ? "from Earshot menu" : "app quit")")
        Log.flush()
    }
}

/// Menu bar icon, call detection loop and recording lifecycle.
final class AppController: NSObject, NSMenuDelegate {
    private lazy var statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let menu = NSMenu()
    private var timer: Timer?
    private var session: Session? {
        didSet { Settings.d.set(session == nil ? 0 : getpid(), forKey: "recordingPID") }
    }
    private let monitor = CallMonitor()
    private let prompt = CallPrompt()
    private var join = JoinGate()
    private var pending: CallCandidate?
    private var clockTimer: Timer?
    private var processing = 0
    private var titleRetryAt: Date?
    private var titleTries = 0
    private var retryStartAt: Date?            // after a failed start (devices switching), try again later
    private var maintenanceTimer: Timer?
    private var rosterAt: Date?                // next look at the call window for participant names
    private var rosterBusy = false
    private(set) var quitFromMenu = false

    func start() {
        Log.info("Earshot \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] ?? "?") launched")
        Paths.ensure()
        menu.delegate = self
        statusItem.menu = menu
        updateIcon()

        Settings.d.removeObject(forKey: "recordingPID")
        Notify.shared.setUp()
        Updates.shared.start()
        ReminderAgent.configure(Settings.reminders)
        Vocabulary.ensureFile()
        Profile.ensureFile()
        // Look up the notes CLIs once off the main thread (a login-shell lookup can take a moment).
        DispatchQueue.global(qos: .utility).async { _ = CLI.find("claude"); _ = CLI.find("codex") }
        Log.info("notes: \(Settings.notesEnabled ? NotesProvider.current.label : "off"), participant names: \(Participants.trusted ? "allowed" : "not allowed")")
        Log.info("launch agent: \(LoginAgent.statusText)\(LoginAgent.launchedByAgent ? ", running under launchd" : ", running as a plain app")")

        // Snapshot unfinished recordings BEFORE detection can start a new one.
        let orphans = Pipeline.orphans()
        Task {
            if !Settings.onboarded {
                await MainActor.run { RecordingMode.choose() }
                await Permissions.requestAll()
                Settings.onboarded = true
            }
            for dir in orphans {
                Log.info("recovering unfinished recording \(dir.lastPathComponent)")
                await Pipeline.shared.enqueue(dir)
            }
            await Pipeline.shared.pruneAudio()
        }

        timer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in self?.tick() }
        timer?.tolerance = 0.5
        let clock = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            guard let self, self.session != nil else { return }
            self.statusItem.button?.toolTip = self.statusLine()
            self.menu.items.first?.title = self.statusLine()
        }
        clockTimer = clock
        RunLoop.main.add(clock, forMode: .common)
        maintenanceTimer = Timer.scheduledTimer(withTimeInterval: Settings.maintenanceSeconds, repeats: true) { [weak self] _ in
            guard let self else { return }
            Updates.shared.checkIfDue()
            let live = self.session?.folder
            Task { await Pipeline.shared.maintenance(live: live) }
            // Running as a plain app although the agent is on (a hand-off fell back): try again while idle,
            // so a crash later is still relaunched.
            if Settings.launchAtLogin, !LoginAgent.launchedByAgent, self.session == nil, self.processing == 0 {
                if LoginAgent.needsRepair { LoginAgent.repair() }
                guard LoginAgent.enabled else { return }
                Log.info("running outside launchd, trying the launch agent again")
                Settings.d.removeObject(forKey: "lastHandoff")
                LoginAgent.handOff()
            }
        }
        maintenanceTimer?.tolerance = 60
        NotificationCenter.default.addObserver(forName: .earshotTranscriptsChanged, object: nil, queue: .main) { [weak self] _ in
            self?.updateIcon()
        }
    }

    func shutdown() {
        // Quitting mid-call: close the files cleanly; the transcript is made on next launch.
        if let s = session {
            _ = s.stop()
            session = nil
        }
    }

    private var autoPaused: Bool {
        if let until = Settings.pausedUntil, until > Date() { return true }
        return false
    }

    // MARK: Detection loop

    func checkReopen() {
        guard let sender = SettingsReopen(defaults: Settings.d).take(for: getpid()) else { return }
        if sender != getpid(), let helper = ProcessRole.reminder.otherApplication, helper.processIdentifier == sender {
            NSRunningApplication.current.activate(from: helper)
        }
        showSettings()
    }

    private func checkUpdateHandoff() {
        Task { @MainActor in
            let queued = await Pipeline.shared.hasWork
            guard UpdateOffer.canInstall(recording: session != nil, processing: processing > 0 || queued,
                                         calling: pending != nil || !monitor.poll().isEmpty) else { return }
            let updates = Updates.shared
            if updates.state == "ready" {
                shutdown()
                Log.info("quit: installing update")
                Log.flush()
                exit(0)
            }
            updates.proceedWhenIdle()
        }
    }

    private func tick() {
        checkReopen()   // fallback if macOS dropped the distributed notification
        // A click may reach the reminder or arrive just before a login handoff.
        // Only the recorder drains these explicit requests and owns the pipeline.
        if let ids = Settings.d.stringArray(forKey: "pendingDocClicks"), !ids.isEmpty {
            Settings.d.removeObject(forKey: "pendingDocClicks")
            for id in ids { Task { await Pipeline.shared.requestDoc(id: id) } }
        }
        if let file = Settings.d.string(forKey: "pendingNotesFile") {
            Settings.d.removeObject(forKey: "pendingNotesFile")
            NotesWindow.shared.show(Paths.transcripts.appendingPathComponent(file))
        }
        let updates = Updates.shared
        if updates.working { updates.refresh() }
        if updates.needsIdle { checkUpdateHandoff() }
        guard Settings.onboarded || session != nil else { return }
        MainActor.assumeIsolated {
            guard NotesArrival.queue.waiting, session == nil else { return }
            guard Participants.trusted, WhenReady.current != .notify else {
                NotesArrival.queue = .init()
                return
            }
            let calling = monitor.poll(question: true)
            NotesArrival.queue.deliver(busy: !calling.isEmpty || monitor.hidePanels || pending != nil,
                                       checked: monitor.lastSweep, choice: WhenReady.current,
                                       browse: { NSWorkspace.shared.open($0) },
                                       local: { NotesWindow.shared.show($0, message: $1) })
        }
        if session == nil, autoPaused || Settings.mode == .manual {
            clearQuestion()
            return
        }
        let callers = monitor.poll(recording: session?.callerName, question: pending != nil || session?.asking == true)
        if monitor.hidePanels { prompt.hide() }
        let now = Date()
        let action = join.step(now, live: !callers.isEmpty, mode: Settings.mode,
                               hold: Settings.mode == .ask ? 0 : Settings.startHoldSeconds, grace: Settings.endGraceSeconds,
                               lastScanFoundCall: monitor.lastScanFoundCall)
        if let s = session {
            switch s.check(now: now, callers: callers, audio: monitor.audio) {
            case .save:
                stopRecording(reason: "quiet after reminder")
                return
            case .ask:
                if monitor.hidePanels { break }
                prompt.show(at: statusItem.button, question: "Still recording. Stop and save?",
                            detail: "If the call ends and it stays quiet for 3 minutes, Earshot saves automatically.",
                            yes: "Stop and Save", no: "Keep Recording") { [weak self, weak s] save in
                    guard let self, let s, self.session === s else { return }
                    if save { self.stopTapped() } else { self.keepTapped() }
                }
            case .continueRecording: prompt.hide()
            }
            if let retry = titleRetryAt, now >= retry {
                // Browser calls are named after capture starts (first try right away, one more 30 s later).
                titleTries += 1
                if let m = BrowserTabs.meeting() {
                    s.updateTitle(app: m.app, title: m.title)
                    if s.callerName == "Chrome" { s.meetingKey = m.key }
                    titleRetryAt = nil
                } else {
                    titleRetryAt = titleTries < 2 ? now.addingTimeInterval(30) : nil
                }
            }
            if !s.asking { sampleParticipants(s, now: now) }
            updateIcon()
            return
        }

        if pending != nil, callers.isEmpty, join.inGrace, !autoPaused, Settings.mode == .ask { return }
        guard !autoPaused, let caller = callers.first, action != .wait else {
            clearQuestion()
            return
        }
        if let retry = retryStartAt, now < retry { return }
        if action == .record {
            clearQuestion()
            startRecording(caller: caller, auto: true)
        } else {
            pending = caller
            guard !monitor.hidePanels else { return }
            prompt.show(at: statusItem.button, question: "Record this \(caller.name) call?",
                        detail: "Tell everyone before recording.", yes: "Record", no: "Not this call") { [weak self] yes in
                if yes { self?.recordOnce() } else { self?.skipCall() }
            }
        }
    }

    private func clearQuestion() {
        pending = nil
        prompt.hide()
    }

    @objc private func skipCall() {
        join.dismiss()
        clearQuestion()
    }

    @objc private func recordOnce() {
        guard let caller = pending, session == nil, !autoPaused, Settings.mode == .ask else { clearQuestion(); return }
        startRecording(caller: caller, auto: false)
    }

    /// Every 45 s during a call, read the names shown in the call window (off the main thread).
    private func sampleParticipants(_ s: Session, now: Date) {
        guard Participants.enabled, Participants.trusted, !rosterBusy, let at = rosterAt, now >= at else { return }
        rosterAt = now.addingTimeInterval(45)
        guard let app = Participants.mainApp(for: s.bundleID) else { return }
        rosterBusy = true
        let pid = app.processIdentifier, browser = s.isBrowserCall
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let names = Participants.sample(pid: pid, isBrowser: browser)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.rosterBusy = false
                if self.session === s, !s.asking { s.addRoster(names) }
            }
        }
    }

    // MARK: Recording

    private func startRecording(caller: CallCandidate?, auto: Bool) {
        guard session == nil else { return }
        clearQuestion()
        var app = caller?.name ?? "Manual"
        let title: String? = nil   // browser calls get their title from the tab once recording runs
        if let c = caller, c.isBrowser {
            // Don't ask Chrome for tab titles yet: a slow Chrome would delay the start of the recording.
            app = "\(c.name) call"
            titleTries = 0
            titleRetryAt = Date()
        }
        do {
            session = try Session(app: app, title: title, bundleID: caller?.bundleID, auto: auto)
            join.dismiss()
            rosterAt = Date().addingTimeInterval(10)
            retryStartAt = nil
        } catch {
            Log.info("could not start recording, retrying in 20 s: code \((error as NSError).code)")
            retryStartAt = Date().addingTimeInterval(20)
        }
        updateIcon()
    }

    private func stopRecording(reason: String) {
        guard let s = session else { return }
        prompt.hide()
        session = nil
        titleRetryAt = nil
        let folder = s.stop()
        Log.info("stop: \(reason)")
        processing += 1
        updateIcon()
        let choice = s.whenReady, query = s.calendarQuery
        Task {
            await Pipeline.shared.finish(folder, choice: choice, calendar: query).value
            await MainActor.run {
                self.processing -= 1
                self.updateIcon()
            }
        }
    }

    // MARK: Menu bar

    func showMenu() {
        statusItem.button?.performClick(nil)
    }

    private func updateIcon() {
        guard let button = statusItem.button else { return }
        if session != nil {
            button.image = BrandGlyph.image(color: .systemRed)          // recording
        } else if processing > 0 {
            button.image = BrandGlyph.image(alpha: 0.55)                // writing transcript and notes
        } else if Settings.mode == .manual || autoPaused {
            button.image = BrandGlyph.image(alpha: 0.3)                 // paused or off
        } else {
            button.image = BrandGlyph.image()                           // listening
        }
        button.toolTip = statusLine()
    }

    private func statusLine() -> String {
        if let s = session {
            return "Recording · \(Fmt.short(Date().timeIntervalSince(s.started))) · \(s.meta.app)"
        }
        if let pending { return "Record this \(pending.name) call?" }
        if processing > 0 { return "Transcribing \(processing == 1 ? "1 call" : "\(processing) calls")…" }
        if Settings.mode == .manual { return "Ready to record" }
        if autoPaused, let until = Settings.pausedUntil {
            let f = DateFormatter(); f.timeStyle = .short
            return "Paused until \(f.string(from: until))"
        }
        return Settings.mode == .ask ? "Ask before recording" : "Listening for calls"
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        populate(menu, status: statusLine(), recording: session != nil, micOff: session?.micOff == true,
                 unavailable: session?.callUnavailable == true, providerMenu: notesMenu())
    }

    func populate(_ menu: NSMenu, status line: String, recording: Bool, micOff: Bool,
                  unavailable: Bool, providerMenu: NSMenuItem) {
        menu.removeAllItems()
        let status = NSMenuItem(title: line, action: nil, keyEquivalent: "")
        status.isEnabled = false
        menu.addItem(status)
        if unavailable {
            menu.addItem(withTitle: "Call audio is unavailable. Retrying…", action: nil, keyEquivalent: "")
        }
        if micOff {
            let warning = unavailable ? "Your mic is off." : "Your mic is off. Earshot can hear the call, but not you or the room."
            let item = NSMenuItem(title: warning, action: nil, keyEquivalent: "")
            let label = NSTextField(wrappingLabelWithString: warning)
            label.font = .systemFont(ofSize: 12)
            label.textColor = .secondaryLabelColor
            label.frame = NSRect(x: 16, y: 3, width: 244, height: 34)
            let holder = NSView(frame: NSRect(x: 0, y: 0, width: 276, height: 42))
            holder.addSubview(label)
            item.view = holder
            menu.addItem(item)
        }
        menu.addItem(.separator())

        let limit = max(0, min(10, Settings.d.integer(forKey: "recentCount")))
        let recent = TranscriptBuilder.recent(max(1, limit))
        if let newest = recent.first {
            let open = item("Open latest notes · " + String(newest.title.prefix(34)), #selector(openTranscript(_:)))
            open.representedObject = newest.file
            open.image = NSImage(systemSymbolName: "doc.text", accessibilityDescription: nil)
            menu.addItem(open)
        }
        if recording {
            if session?.asking == true { menu.addItem(item("Keep Recording", #selector(keepTapped))) }
            menu.addItem(item("Stop and Save", #selector(stopTapped)))
            menu.addItem(item("Stop and Discard", #selector(discardTapped)))
        } else if let pending {
            menu.addItem(item("Record this \(pending.name) call", #selector(recordOnce)))
            menu.addItem(item("Not this call", #selector(skipCall)))
        } else {
            menu.addItem(item("Start Recording Now", #selector(startTapped)))
        }
        menu.addItem(.separator())

        if autoPaused {
            menu.addItem(item("Resume Call Detection", #selector(resumeTapped)))
        } else if Settings.mode != .manual {
            menu.addItem(item("Pause for 1 Hour", #selector(pauseTapped)))
        }
        menu.addItem(.separator())

        if recent.count > 1 {
            let header = NSMenuItem(title: "Recent", action: nil, keyEquivalent: "")
            header.isEnabled = false
            menu.addItem(header)
            for r in recent.dropFirst() {
                let it = item(Self.recentLabel(r.title, r.started), #selector(openTranscript(_:)))
                it.representedObject = r.file
                menu.addItem(it)
            }
        }
        let docs = NSMenu()
        for r in recent {
            let label = Self.recentLabel(r.title, r.started)
            if let link = r.link, !link.isEmpty {
                let copy = item("Copy Claude page link: \(label)", #selector(copyNotesLink(_:)))
                copy.representedObject = link
                docs.addItem(copy)
            } else if !r.id.isEmpty, let meta = SessionMeta.load(Paths.audio.appendingPathComponent(r.id)), meta.notes == "done",
                      FileManager.default.fileExists(atPath: Paths.audio.appendingPathComponent(r.id).appendingPathComponent("notes.json").path),
                      meta.notesDoc == nil {
                let make = item("Make Claude page: \(label)", #selector(makeDoc(_:)))
                make.representedObject = r.id
                make.toolTip = "Send just these notes to Claude Code to create a private Claude page."
                docs.addItem(make)
            }
        }
        if !docs.items.isEmpty {
            let top = NSMenuItem(title: "Claude page", action: nil, keyEquivalent: "")
            top.submenu = docs
            menu.addItem(top)
        }
        menu.addItem(item("All Notes", #selector(openNotes)))
        menu.addItem(item("All Transcripts", #selector(openFolder)))
        menu.addItem(item("Action Items", #selector(openActionItems)))
        menu.addItem(.separator())

        menu.addItem(providerMenu)
        if Participants.enabled && !Participants.trusted {
            menu.addItem(item("Allow Participant Names…", #selector(allowParticipantsTapped)))
        }
        menu.addItem(.separator())
        if let offer = Updates.shared.offer {
            menu.addItem(item("Earshot \(offer.version) Available…", #selector(showSettings)))
        }
        menu.addItem(item("Check for Updates…", #selector(checkUpdates)))
        let dock = item("Show in Dock", #selector(toggleDock))
        dock.state = Settings.showInDock ? .on : .off
        menu.addItem(dock)
        let settings = item("Settings…", #selector(showSettings))
        settings.keyEquivalent = ","
        menu.addItem(settings)
        menu.addItem(item("Quit Earshot", #selector(quitTapped)))
    }

    /// "Tue 12/10  Spring launch review", trimmed so the menu stays narrow.
    static func recentLabel(_ title: String, _ started: String) -> String {
        var day = String(started.prefix(10))
        let p = DateFormatter(); p.dateFormat = "yyyy-MM-dd"; p.locale = Locale(identifier: "en_US_POSIX")
        if let d = p.date(from: day) {
            let f = DateFormatter()
            f.dateFormat = Calendar.current.isDateInToday(d) ? "'Today'" : (Calendar.current.isDateInYesterday(d) ? "'Yesterday'" : "EEE M/d")
            day = f.string(from: d)
        }
        let t = title.count > 38 ? String(title.prefix(37)) + "…" : title
        return "\(day)  \(t)"
    }

    /// Notes submenu: on/off, then each provider with its models. One click picks provider and model together.
    private func notesMenu() -> NSMenuItem {
        let current = NotesProvider.current
        let top = NSMenuItem(title: Settings.notesEnabled ? "Notes: \(current.modelLabel)" : "Notes: Off", action: nil, keyEquivalent: "")
        let sub = NSMenu()
        let on = item("Write Notes After Each Call", #selector(toggleNotes))
        on.state = Settings.notesEnabled ? .on : .off
        sub.addItem(on)
        // Only providers that are ready (plus the current one) so the menu stays short; the rest are in Settings.
        for p in NotesProvider.allCases where p.problem == nil || p == current {
            sub.addItem(.separator())
            let header = NSMenuItem(title: p.problem.map { "\(p.label) (\($0))" } ?? p.label, action: nil, keyEquivalent: "")
            header.isEnabled = false
            sub.addItem(header)
            var choices = ModelCatalog.choices(p)
            // A model set by hand that isn't in the list still shows, so it can be seen and switched back to.
            if !p.model.isEmpty, !choices.contains(where: { $0.id == p.model }) {
                choices.insert(.init(id: p.model, label: p.model, note: "custom"), at: 0)
            }
            let usable = p.problem == nil || (p == .api && !APIConfig.baseURL.isEmpty)
            for c in choices {
                let it = item(c.note.isEmpty ? c.label : "\(c.label)  ·  \(c.note)", #selector(pickModel(_:)))
                it.representedObject = [p.rawValue, c.id]
                it.state = (p == current && c.id == p.model) ? .on : .off
                it.indentationLevel = 1
                it.isEnabled = usable
                if !usable { it.target = nil; it.action = nil }
                sub.addItem(it)
            }
        }
        sub.addItem(.separator())
        if !TranscriptBuilder.recentIDs(1).isEmpty {
            sub.addItem(item("Redo Notes for Last Call", #selector(redoNotesTapped)))
        }
        sub.addItem(item("More Notes Settings…", #selector(notesSettingsTapped)))
        top.submenu = sub
        return top
    }

    private func item(_ title: String, _ action: Selector) -> NSMenuItem {
        let it = NSMenuItem(title: title, action: action, keyEquivalent: "")
        it.target = self
        return it
    }

    @objc private func startTapped() {
        startRecording(caller: monitor.poll().first, auto: false)
    }

    @objc private func keepTapped() {
        session?.keepRecording()
        prompt.hide()
    }

    @objc private func stopTapped() {
        join.dismiss()
        stopRecording(reason: "stopped from menu")
    }

    @objc private func discardTapped() {
        join.dismiss()
        prompt.hide()
        titleRetryAt = nil
        session?.discard()
        session = nil
        updateIcon()
    }

    @objc private func pauseTapped() {
        pauseForAnHour()
    }

    func pauseForAnHour() {
        Settings.pausedUntil = Date().addingTimeInterval(3600)
        Log.info("auto-record paused for 1 hour")
        updateIcon()
    }

    @objc private func resumeTapped() {
        Settings.pausedUntil = nil
        updateIcon()
    }

    @objc private func openTranscript(_ sender: NSMenuItem) {
        if let url = sender.representedObject as? URL { NotesWindow.shared.show(url) }
    }

    @objc private func makeDoc(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        Task { await Pipeline.shared.requestDoc(id: id) }
    }

    @objc private func copyNotesLink(_ sender: NSMenuItem) {
        if let link = sender.representedObject as? String { NotesDoc.copy(link) }
    }

    @objc private func openNotes() {
        try? FileManager.default.createDirectory(at: Paths.notes, withIntermediateDirectories: true)
        NSWorkspace.shared.open(Paths.notes)
    }

    @objc private func openFolder() {
        Paths.ensure()
        NSWorkspace.shared.open(Paths.transcripts)
    }

    @objc private func openActionItems() {
        if !FileManager.default.fileExists(atPath: ActionItems.url.path) {
            try? "# Action Items\n\nYour to-dos and what you're waiting on, from every recorded call, newest first.\n"
                .write(to: ActionItems.url, atomically: true, encoding: .utf8)
        }
        NSWorkspace.shared.open(ActionItems.url)
    }

    @objc private func openVocabulary() {
        Vocabulary.ensureFile()
        NSWorkspace.shared.open(Vocabulary.url)
    }

    @objc private func openProfile() {
        Profile.ensureFile()
        NSWorkspace.shared.open(Profile.url)
    }

    @objc private func allowParticipantsTapped() {
        NSApp.activate()
        Participants.requestAccess()
    }

    @objc private func pickModel(_ sender: NSMenuItem) {
        guard let pair = sender.representedObject as? [String], pair.count == 2, let p = NotesProvider(rawValue: pair[0]) else { return }
        setModel(pair[1], for: p)
        Settings.d.set(p.rawValue, forKey: "notesProvider")
        if !Settings.notesEnabled { Settings.notesEnabled = true }
        Log.info("notes provider: \(p.label)")
    }

    private func setModel(_ m: String, for p: NotesProvider) {
        guard p != .local else { return }
        let key = ["claude": "notesModel", "codex": "codexModel", "api": "apiModel"][p.rawValue]!
        Settings.d.set(m, forKey: key)
    }




    @objc private func toggleDock() {
        let window = NSApp.mainWindow
        Settings.showInDock.toggle()
        EarshotMain.applyDockPreference()
        if let window, window.isVisible { window.presentInFront() }
    }

    @objc private func checkUpdates() { showSettings(); Updates.shared.check() }
    @objc func showSettings() { SettingsWindow.shared.app = self; SettingsWindow.shared.show() }
    @objc private func notesSettingsTapped() { SettingsWindow.shared.app = self; SettingsWindow.shared.show(.notes) }

    // Hooks for the settings window.
    var isRecording: Bool { session != nil }
    func refreshIcon() { if pending != nil { clearQuestion() }; updateIcon() }
    func redoLastNotes() { redoNotesTapped() }
    func showPermissions() { permissionsTapped() }
    func setLaunchAtLogin(_ on: Bool) { if on != LoginAgent.enabled { toggleLogin() } }

    @objc private func toggleNotes() {
        Settings.notesEnabled.toggle()
    }

    @objc private func redoNotesTapped() {
        guard let last = TranscriptBuilder.recentIDs(1).first else { return }
        let folder = Paths.audio.appendingPathComponent(last)
        processing += 1
        updateIcon()
        Task {
            await Pipeline.shared.redoNotes(folder: folder)
            await MainActor.run { self.processing -= 1; self.updateIcon() }
        }
    }

    @objc private func openLog() {
        NSWorkspace.shared.open(Log.url)
    }

    @objc private func toggleLogin() {
        let enable = !LoginAgent.enabled
        Settings.launchAtLogin = enable
        if !enable, let s = session { _ = s.stop(); session = nil }   // turning it off restarts Earshot; keep the audio
        if enable, let s = session { _ = s.stop(); session = nil }   // turning it on hands off to the agent's copy
        LoginAgent.set(enable)
        if enable, LoginAgent.enabled, !LoginAgent.launchedByAgent {
            Settings.d.removeObject(forKey: "lastHandoff")
            LoginAgent.handOff()
        }
    }

    @objc private func permissionsTapped() {
        Task {
            let report = await Permissions.requestAll()
            await MainActor.run {
                let alert = NSAlert()
                alert.messageText = "Earshot permissions"
                alert.informativeText = report.joined(separator: "\n")
                NSApp.activate()
                alert.runModal()
            }
        }
    }

    @objc private func quitTapped() {
        quitFromMenu = true
        NSApp.terminate(nil)
    }
}

/// The Earshot mark for the menu bar: a wave that settles into two lines of text.
enum BrandGlyph {
    static func image(color: NSColor? = nil, alpha: CGFloat = 1) -> NSImage {
        let img = NSImage(size: NSSize(width: 18, height: 18), flipped: true) { _ in
            let c = (color ?? .black).withAlphaComponent(alpha)
            c.setStroke()
            let wave = NSBezierPath()
            let x0: CGFloat = 2.5, w: CGFloat = 13
            for i in 0...80 {
                let t = CGFloat(i) / 80
                let k = min(1, t / 0.66)
                let ease = 1 - (k * k * (3 - 2 * k))
                let pt = NSPoint(x: x0 + t * w, y: 5.2 - sin(t * .pi * 4.6) * 2.1 * ease)
                i == 0 ? wave.move(to: pt) : wave.line(to: pt)
            }
            for p in [wave] { p.lineWidth = 1.7; p.lineCapStyle = .round; p.lineJoinStyle = .round; p.stroke() }
            for (y, len) in [(CGFloat(10), CGFloat(10.5)), (CGFloat(14.2), CGFloat(6.8))] {
                let l = NSBezierPath(); l.move(to: NSPoint(x: x0, y: y)); l.line(to: NSPoint(x: x0 + len, y: y))
                l.lineWidth = 1.7; l.lineCapStyle = .round; l.stroke()
            }
            return true
        }
        img.isTemplate = color == nil
        img.accessibilityDescription = "Earshot"
        return img
    }
}
