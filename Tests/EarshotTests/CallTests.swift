import AVFAudio
import Foundation
import Testing
@testable import Earshot

@Test func callEvidence() {
    let media = AudioProc(object: 1, pid: 99999, bundleID: "com.google.Chrome", input: false, output: true)
    let alert = AudioProc(object: 2, pid: 99998, bundleID: "com.tinyspeck.slackmacgap", input: false, output: true)
    #expect(CallDetector.activeCallers([media, alert]).isEmpty)
    let meet = CallCandidate(name: "Chrome", bundleID: "com.google.Chrome", isBrowser: true)
    for title in ["Leave call (⌘D)", "End meeting", "Leave huddle", "Hang up"] {
        #expect(MeetingControls.joined(title, browser: true))
    }
    for title in ["Play", "Notifications", "Join meeting", "Leave", "Leave a comment", "Meeting ended"] {
        #expect(!MeetingControls.joined(title, browser: true))
    }
    var controls = MeetingControls.State()
    controls.inspect("Share screen", browser: false)
    #expect(!controls.sharing)
    controls.inspect("Stop presenting", browser: true)
    #expect(controls.sharing && !controls.live)
    controls.inspect("Leave call", browser: true)
    #expect(controls.sharing && controls.live)
    #expect(CallMonitor.combine(inputs: [], joined: []).isEmpty)
    for mic in [true, false, false, true] {
        #expect(CallMonitor.combine(inputs: mic ? [meet] : [], joined: [meet]).count == 1)
    }
}

@Test func callTracks() throws {
    let start = Date()
    var level = TrackActivity()
    level.observe(peak: 0, at: start)
    #expect(level.silentInput(since: start, now: start.addingTimeInterval(6)))
    level.observe(peak: 0.0001, at: start.addingTimeInterval(7))
    #expect(!level.silentInput(since: start, now: start.addingTimeInterval(8)))
    #expect(level.audible == nil)
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".caf")
    defer { try? FileManager.default.removeItem(at: url) }
    let host = mach_absolute_time()
    let writer = try TrackWriter(url: url, startHost: host)
    for (i, hz) in [48000, 44100].enumerated() {
        let fmt = try #require(AVAudioFormat(standardFormatWithSampleRate: Double(hz), channels: 2))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: 4096))
        buffer.frameLength = 4096
        for c in 0...1 { buffer.floatChannelData![c].update(repeating: Float(i+1) / 4, count: 4096) }
        writer.append(buffer, hostTime: host + AVAudioTime.hostTime(forSeconds: Double(i)))
    }
    writer.close()
    #expect(writer.seconds > 1.08)
    #expect(writer.peakLevel > 0.45)
    #expect(writer.recent.audible != nil)
    let f = try AVAudioFile(forReading: url)
    let b = try #require(AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: 20000))
    try f.read(into: b)
    #expect(b.floatChannelData![0][500] > 0.2)
    #expect(b.floatChannelData![0][10000] == 0)
    #expect(b.floatChannelData![0][16500] > 0.4)
}

@Test func joinChoices() throws {
    let suite = "ModeTests." + UUID().uuidString
    let d = try #require(UserDefaults(suiteName: suite))
    defer { d.removePersistentDomain(forName: suite) }
    for (setup, old, expected) in [(false, nil, RecordingMode.ask), (true, nil, .always),
                                    (true, false, .manual), (true, true, .always)] as [(Bool, Bool?, RecordingMode)] {
        d.removeObject(forKey: "recordingMode")
        d.set(setup, forKey: "onboarded")
        d.set(old, forKey: "autoRecord")
        RecordingMode.migrate(d)
        #expect(d.string(forKey: "recordingMode") == expected.rawValue)
        d.set("ask", forKey: "recordingMode")
        RecordingMode.migrate(d)
        #expect(d.string(forKey: "recordingMode") == "ask")
    }
    var gate = JoinGate()
    let now = Date()
    func vote(_ t: Double, _ live: Bool = true, _ mode: RecordingMode = .ask) -> JoinGate.Action {
        gate.step(now.addingTimeInterval(t), live: live, mode: mode, hold: mode == .ask ? 0 : 6, grace: 45)
    }
    #expect(vote(0) == .ask)
    gate.dismiss()
    #expect(vote(10, false) == .wait)
    for t in stride(from: 20.0, through: 600, by: 2) { #expect(vote(t) == .wait) }
    #expect(vote(646, false) == .wait)
    #expect(vote(648) == .ask)
    #expect(vote(700, true, .manual) == .wait)
    #expect(vote(750, true, .always) == .wait)
    #expect(vote(756, true, .always) == .record)
}

@Test func stopAndSave() {
    let start = Date()
    var watch = RecordingWatch(joined: start)
    func step(_ second: Double, live: Bool = false, audible: Double = 0) -> RecordingWatch.Action {
        watch.step(now: start.addingTimeInterval(second), live: live,
                   audible: start.addingTimeInterval(audible))
    }
    #expect(step(44) == .continueRecording)
    #expect(step(45) == .ask)
    #expect(step(224) == .ask)
    #expect(step(225, audible: 200) == .save)
    #expect(step(230, live: true, audible: 230) == .continueRecording)
    #expect(step(1000, live: true) == .ask)
    #expect(step(7200, live: true) == .ask)
    #expect(step(7246) == .ask)
    #expect(step(7425) == .save)
    watch = RecordingWatch(joined: nil)
    #expect(step(599) == .continueRecording)
    #expect(step(600) == .ask)
    watch.keep(start.addingTimeInterval(610))
    #expect(step(1509) == .continueRecording)
    #expect(step(1510) == .ask)
    #expect(step(1690) == .save)
    #expect(step(1691, audible: 1691) == .continueRecording)
}

@Test func endedCallIgnoresRoomAndOtherApps() throws {
    let start = Date()
    let music = AudioProc(object: 1, pid: 99999, bundleID: "com.apple.Music", input: false, output: true)
    let zoom = AudioProc(object: 2, pid: 99998, bundleID: "us.zoom.xos.helper", input: false, output: true)
    let mixed = CallerPlayback([zoom, music], caller: "Zoom")
    #expect(mixed.objects == [2])
    #expect(CallerPlayback([music], caller: "Zoom").objects.isEmpty)
    // Music finishes between snapshots. The only remaining app is Zoom,
    // running its output stream but actually sending zeros.
    let solo = CallerPlayback([zoom], caller: "Zoom")
    #expect(solo.playing && solo.objects == [2])
    let meter = CallerMeter()
    let silence = try #require(AVAudioPCMBuffer(pcmFormat: TrackWriter.outFormat, frameCapacity: 64))
    silence.frameLength = 64
    silence.floatChannelData![0].update(repeating: 0, count: 64)
    var watch = RecordingWatch(joined: start)
    for second in 0...225 {
        let t = start.addingTimeInterval(Double(second))
        meter.observe(silence, at: t)
        let action = watch.step(now: t, live: false, audible: t, callerSound: meter.lastSound)
        #expect(action == (second < 45 ? .continueRecording : second < 225 ? .ask : .save))
        #expect(watch.cutoff == start.addingTimeInterval(45))
    }
    var room = RecordingWatch(joined: nil)
    #expect(room.step(now: start, live: true, audible: start) == .continueRecording)
    let later = start.addingTimeInterval(3600)
    #expect(room.step(now: later, live: false, audible: later) == .continueRecording)
    #expect(room.cutoff == nil)
}

@Test func missedCallAndExplicitContinuation() throws {
    let start = Date()
    let meter = CallerMeter()
    let speech = try #require(AVAudioPCMBuffer(pcmFormat: TrackWriter.outFormat, frameCapacity: 64))
    speech.frameLength = 64
    speech.floatChannelData![0].update(repeating: 0.2, count: 64)
    var watch = RecordingWatch(joined: start)
    func tick(_ second: Double, sound: Bool = false) -> RecordingWatch.Action {
        let t = start.addingTimeInterval(second)
        if sound { meter.observe(speech, at: t) }
        return watch.step(now: t, live: false, audible: t, callerSound: meter.lastSound)
    }
    #expect(tick(45) == .ask)
    for i in stride(from: 220, through: 1000, by: 30) {
        #expect(tick(Double(i), sound: true) == .continueRecording)
        #expect(watch.cutoff == start.addingTimeInterval(Double(i + 45)))
    }
    #expect(tick(1045) == .ask)
    #expect(tick(1224) == .ask)
    #expect(tick(1225) == .save)
    watch.keep(start.addingTimeInterval(1225))
    #expect(tick(3700) == .continueRecording)
    #expect(watch.cutoff == nil)
}

@Test func bothTracksHoldUntilDecision() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let host = mach_absolute_time()
    let buffer = try #require(AVAudioPCMBuffer(pcmFormat: TrackWriter.outFormat, frameCapacity: 16000))
    buffer.frameLength = 16000
    for track in ["me", "them"] {
        for choice in ["stop", "auto", "keep", "resumed"] {
            let url = folder.appendingPathComponent("\(track)-\(choice).caf")
            let writer = try TrackWriter(url: url, startHost: host, allowSeconds: 45.5)
            for second in 44...47 {
                let channel = buffer.floatChannelData![0]
                channel.update(repeating: 0.25, count: 16000)
                if second == 45 { (channel + 8000).update(repeating: 0.75, count: 8000) }
                if second > 45 { channel.update(repeating: 0.75, count: 16000) }
                #expect(CallerMeter.audible(buffer))
                writer.append(buffer, hostTime: host + AVAudioTime.hostTime(forSeconds: Double(second)))
            }
            #expect(writer.seconds <= 45.5)
            if choice == "keep" { writer.allow(through: nil) }
            if choice == "resumed" { writer.allow(through: 92) }
            writer.close()
            let saved = try AVAudioFile(forReading: url)
            let all = try #require(AVAudioPCMBuffer(pcmFormat: saved.processingFormat, frameCapacity: 800000))
            try saved.read(into: all)
            let samples = UnsafeBufferPointer(start: all.floatChannelData![0], count: Int(all.frameLength))
            if choice == "keep" || choice == "resumed" {
                #expect(abs(saved.length - 768000) <= 1)
                #expect(samples.last! > 0.7)
            } else {
                #expect(abs(saved.length - 728000) <= 1)
                #expect(samples.max()! < 0.3)
            }
        }
    }
}

@Test func scanSchedule() {
    var policy = ScanSchedule()
    let start = Date()
    func due(_ seconds: Double, _ names: Set<String> = [], recording: String? = nil, question: Bool = false) -> ScanSchedule.Scope? {
        policy.due(now: start.addingTimeInterval(seconds), active: names, recording: recording, question: question)
    }
    #expect(due(0) == .all)
    #expect(due(2) == nil)
    #expect(due(4, ["Chrome"]) == .only(["Chrome"]))
    #expect(due(6, ["Slack"], recording: "Chrome") == .only(["Slack", "Chrome"]))
    #expect(due(8, recording: "Zoom") == .only(["Zoom"]))
    #expect(due(58) == nil)
    #expect(due(60) == .all)
    #expect(due(62, question: true) == .all)
    #expect(due(64, question: true) == .all)
    #expect(due(66) == nil)
}

@Test func scanCostFixture() {
    // Deterministic requests and visited nodes, without real process inspection.
    // Use the same button classifier before and after scheduling.
    let apps = [("Slack", 1200), ("Chrome", 1800)]
    let start = Date()
    func measure(before: Bool, inCall: Bool) -> (scans: Int, nodes: Int, joins: Int, shares: Int) {
        var schedule = ScanSchedule()
        var scans = 0, nodes = 0, joins = 0, shares = 0
        for tick in 0..<300 {
            let active: Set<String> = inCall ? ["Slack"] : []
            let scope = before ? ScanSchedule.Scope.all : schedule.due(now: start.addingTimeInterval(Double(tick * 2)),
                active: active, recording: inCall ? "Slack" : nil, question: false)
            for (app, count) in apps where scope?.includes(app) == true {
                scans += 1
                var result = MeetingControls.State()
                for index in 0..<count {
                    nodes += 1
                    if index % 100 == 0 { result.inspect("Settings", browser: app == "Chrome") }
                    if inCall && app == "Slack" {
                        if index == count - 2 { result.inspect("Leave huddle", browser: false) }
                        if index == count - 1 { result.inspect("Stop sharing", browser: false) }
                    }
                }
                if result.live { joins += 1 }
                if result.sharing { shares += 1 }
            }
        }
        return (scans, nodes, joins, shares)
    }
    for inCall in [false, true] {
        let before = measure(before: true, inCall: inCall)
        let after = measure(before: false, inCall: inCall)
        print("Ten-minute fixture inCall=\(inCall): before \(before), after \(after)")
        #expect(before.scans == 600 && before.nodes == 900000)
        #expect(after.scans == (inCall ? 310 : 20))
        #expect(after.nodes == (inCall ? 378000 : 30000))
        #expect(after.joins == before.joins && after.shares == before.shares)
        if inCall { #expect(after.joins == 300 && after.shares == 300) }
    }
}

@Test func mutedJoinBetweenSweeps() {
    var cache = MeetingCache(), gate = JoinGate()
    let start = Date(), slack = CallCandidate(name: "Slack", bundleID: "slack", isBrowser: false)
    func tick(_ seconds: Double) -> JoinGate.Action {
        let now = start.addingTimeInterval(seconds)
        return gate.step(now, live: !cache.recent(now).isEmpty, mode: .ask,
                         hold: 0, grace: 45, lastScanFoundCall: cache.hasMatch)
    }
    cache.update(.all, found: [slack], now: start)
    cache.update(.only(["Chrome"]), found: [], now: start.addingTimeInterval(2))
    #expect(tick(6) == .ask)
    gate.dismiss()
    #expect(cache.recent(start.addingTimeInterval(12)).isEmpty)
    #expect(tick(58) == .wait)
    cache.update(.all, found: [slack], now: start.addingTimeInterval(60))
    #expect(tick(62) == .wait)
    cache.update(.all, found: [], now: start.addingTimeInterval(120))
    #expect(tick(124) == .wait)
    cache.update(.all, found: [slack], now: start.addingTimeInterval(180))
    #expect(tick(182) == .ask)
}
