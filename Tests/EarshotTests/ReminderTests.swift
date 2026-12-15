import Foundation
import Testing
@testable import Earshot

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
