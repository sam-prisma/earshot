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
