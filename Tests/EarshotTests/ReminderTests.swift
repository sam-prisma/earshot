import AppKit
import Testing
@testable import Earshot

extension ScratchCalls {
    @Test @MainActor func cancelIsDefault() {
        _ = NSApplication.shared
        let alert = AppDelegate.quitAlert()
        alert.layout()
        #expect(alert.buttons.map(\.title) == ["Cancel", "Pause for 1 Hour", "Quit"])
        #expect(alert.window.defaultButtonCell === alert.buttons[0].cell)
    }

    @Test @MainActor func dockMenu() throws {
        let suite = "DockTests." + UUID().uuidString
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        let app = NSApplication.shared
        let old = (Settings.d, Paths.scratch, app.activationPolicy())
        Settings.d = try #require(UserDefaults(suiteName: suite))
        Paths.scratch = root
        defer {
            app.setActivationPolicy(old.2)
            Settings.d.removePersistentDomain(forName: suite)
            (Settings.d, Paths.scratch) = (old.0, old.1)
            try? FileManager.default.removeItem(at: root)
        }
        let controller = AppController()
        let menu = NSMenu()
        func populate() throws -> NSMenuItem {
            controller.populate(menu, status: "Ready", recording: false, micOff: false,
                                unavailable: false, providerMenu: NSMenuItem())
            return try #require(menu.item(withTitle: "Show in Dock"))
        }
        // Startup reads this choice before applicationDidFinishLaunching registers defaults.
        EarshotMain.applyDockPreference()
        #expect(app.activationPolicy() == .accessory)
        Settings.registerDefaults()
        #expect(try populate().state == .off)
        menu.performActionForItem(at: menu.indexOfItem(withTitle: "Show in Dock"))
        #expect(app.activationPolicy() == .regular)
        Settings.d = try #require(UserDefaults(suiteName: suite))
        #expect(try populate().state == .on)
        app.setActivationPolicy(.accessory)
        EarshotMain.applyDockPreference()
        #expect(app.activationPolicy() == .regular)
        menu.performActionForItem(at: menu.indexOfItem(withTitle: "Show in Dock"))
        #expect(app.activationPolicy() == .accessory)
        #expect(try populate().state == .off)
        #expect(Settings.mode == .ask)
        #expect(Settings.confirmQuit)
        #expect(menu.item(withTitle: "Quit Earshot")?.action != #selector(NSApplication.terminate(_:)))
        #expect(EarshotMain.mainMenu().items.first?.submenu?.item(withTitle: "Quit Earshot")?.keyEquivalent == "q")
    }
}

@Test func reminders() throws {
    let zoom = try #require(CallApps.classify(AudioProc(object: 1, pid: 99999, bundleID: "us.zoom.xos", input: true, output: false)))
    let dictation = CallApps.classify(AudioProc(object: 2, pid: 99998, bundleID: "example.dictation", input: true, output: false))
    let start = Date()
    var gate = ReminderGate()
    func check(_ second: Double, _ caller: CallCandidate?, running: Bool = false, auto: Bool = true,
               recording: Bool = false, paused: Bool = false) -> Bool {
        gate.check(now: start.addingTimeInterval(second), caller: caller, recorderRunning: running,
                   autoRecord: auto, recording: recording, paused: paused, hold: 6, grace: 45)
    }
    #expect(dictation == nil)
    #expect(!check(0, dictation))
    #expect(!check(10, dictation))
    #expect(!check(11, zoom))
    #expect(!check(16, zoom))
    #expect(check(17, zoom))
    #expect(!check(24, zoom))
    #expect(!check(27, nil))
    #expect(!check(32, zoom, running: true, auto: false))
    #expect(!check(50, zoom, running: true, auto: false))
    #expect(!check(51, nil))
    #expect(!check(96, nil))
    #expect(!check(97, zoom, running: true, auto: false))
    #expect(!check(104, zoom, running: true, auto: false, recording: true))
    #expect(!check(107, zoom, running: true))
    #expect(!check(110, zoom, paused: true))
    #expect(!check(113, zoom, running: true, auto: false, paused: true))
    #expect(check(116, zoom, running: true, auto: false))
    #expect(!check(119, zoom))
    print("PASS quit, Auto-Record off, pause, recording, dictation, hold, repeat, dropout, next call")
}

@Test func settingsReopen() throws {
    let suite = "ReopenTests." + UUID().uuidString
    let writer = try #require(UserDefaults(suiteName: suite))
    defer { writer.removePersistentDomain(forName: suite) }
    let helper = SettingsReopen(defaults: writer)
    let recorder = SettingsReopen(defaults: try #require(UserDefaults(suiteName: suite)))
    let now = Date()

    // Recorder first. The notification and fallback tick must not both open Settings.
    #expect(recorder.take(for: 101, now: now) == nil)
    helper.send(to: 101, from: 202, now: now)
    #expect(recorder.take(for: 101, now: now) == 202)
    #expect(recorder.take(for: 101, now: now) == nil)

    // Helper first. No observer existed when the wake-up was posted.
    helper.send(to: 303, from: 202, now: now)
    let starting = SettingsReopen(defaults: try #require(UserDefaults(suiteName: suite)))
    #expect(starting.take(for: 303, now: now.addingTimeInterval(5)) == 202)

    // A replacement recorder cannot inherit a request, even inside the time limit.
    helper.send(to: 303, from: 202, now: now)
    #expect(recorder.take(for: 404, now: now.addingTimeInterval(1)) == nil)
    #expect(recorder.take(for: 303, now: now.addingTimeInterval(11)) == nil)
    #expect(recorder.take(for: 303, now: now) == nil)
    print("PASS reopen: running, starting, one-shot, replacement PID and expired request")
}

private func roleDirectory(_ pid: pid_t) -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent("RoleTests-\(pid)")
}

@Test func processRoles() async throws {
    let dir = roleDirectory(getpid())
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: dir) }
    let helper = ProcessRole(.reminder, in: dir)
    let recorder = ProcessRole(.recorder, in: dir)
    defer { withExtendedLifetime((helper, recorder)) {} }
    #expect(try helper.claim())

    // The parent only holds the helper role. Even a foreground helper cannot
    // prevent the child from claiming the recorder role.
    await #expect(processExitsWith: .success) {
        let dir = roleDirectory(getppid())
        let helper = ProcessRole(.reminder, in: dir)
        let recorder = ProcessRole(.recorder, in: dir)
        guard helper.otherPID == getppid(), recorder.otherPID == nil, try recorder.claim() else { exit(1) }
        withExtendedLifetime(recorder) { _exit(0) }
    }
    // Abrupt exit left the file, but the kernel must have released its lock.
    #expect(recorder.otherPID == nil)
    #expect(try recorder.claim())
    await #expect(processExitsWith: .success) {
        let recorder = ProcessRole(.recorder, in: roleDirectory(getppid()))
        guard recorder.otherPID == getppid(), try !recorder.claim() else { exit(1) }
    }
    print("PASS independent helper, recorder exit and restart, duplicate recorder refused")
}
