import Darwin
import Foundation

/// What we know about one recording, saved next to its audio as session.json.
struct SessionMeta: Codable {
    var id: String
    var app: String            // "Teams", "Google Meet", "Slack", "Manual"
    var title: String?
    var bundleID: String?
    var auto: Bool
    var started: Date
    var ended: Date?
    var status: String         // recording, recorded, done, discarded, failed
    var transcript: String?    // file name in Transcripts/
    var attempts: Int?         // transcription attempts, for retries
    var notes: String?         // nil/pending, done, failed, off
    var notesDestination: String?
    var localNotesOnly: Bool?

    mutating func rememberNotesChoice() {
        let provider = NotesProvider.current
        notesDestination = provider.destination
        localNotesOnly = provider == .local
        notes = Settings.notesEnabled ? nil : "off"
    }

    var allowsNotes: Bool {
        let provider = NotesProvider.current
        guard Settings.notesEnabled, notes != "off" else { return false }
        if provider == .local { return true }
        return localNotesOnly != true && notesDestination != "unconfigured" && notesDestination == provider.destination
    }
    var notesAttempts: Int?
    var invited: [String]?              // Calendar choices only, never evidence of attendance
    var roster: [String: Int]?           // names seen in the call window -> how many samples showed them
    var speakerNames: [String: String]?  // "Speaker 2" -> "Maya", from the notes model
    var notesDoc: String?      // shareable Claude Doc: nil, done, failed or mismatch (link lives in the transcript)
    var notesDocAttempts: Int?

    static func load(_ folder: URL) -> SessionMeta? {
        guard let data = try? Data(contentsOf: folder.appendingPathComponent("session.json")) else { return nil }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        guard let meta = try? dec.decode(SessionMeta.self, from: data),
              Paths.isLeaf(meta.id), meta.id == folder.lastPathComponent,
              meta.transcript.map(Paths.isTranscript) ?? true else { return nil }
        return meta
    }

    func save(_ folder: URL) {
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? enc.encode(self) {
            try? data.write(to: folder.appendingPathComponent("session.json"), options: .atomic)
        }
    }
}

/// A live recording: two tracks (me.caf from the mic, them.caf from call audio).
final class Session {
    let folder: URL
    private(set) var meta: SessionMeta
    private let me: TrackWriter
    private let them: TrackWriter
    private var mic: MicCapture?
    private var sys: SystemAudioCapture?

    var started: Date { meta.started }
    private let calendarEnabled = CalendarNames.enabled
    var meetingKey: String?
    var calendarQuery: CalendarNames.Query? {
        calendarEnabled && CalendarNames.enabled ? .init(started: started, meeting: meetingKey) : nil
    }
    let whenReady = WhenReady.current
    let callerName: String?
    private let meter = CallerMeter()
    private var watch: RecordingWatch
    var asking: Bool { watch.asking }

    init(app: String, title: String?, bundleID: String?, auto: Bool) throws {
        callerName = bundleID == nil ? nil : (app.hasSuffix(" call") ? String(app.dropLast(5)) : app)
        Paths.ensure()
        let now = Date()
        let grace = Settings.endGraceSeconds
        watch = RecordingWatch(joined: callerName == nil ? nil : now, grace: grace)
        let limit = callerName == nil ? nil : grace
        let startHost = mach_absolute_time()
        let id = Fmt.sessionID(now) + "-" + UUID().uuidString.prefix(4).lowercased()
        folder = Paths.audio.appendingPathComponent(id)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        meta = SessionMeta(id: id, app: app, title: title, bundleID: bundleID, auto: auto,
                           started: now, ended: nil, status: "recording", transcript: nil, attempts: nil, notes: nil, notesAttempts: nil,
                           roster: nil, speakerNames: nil)
        meta.rememberNotesChoice()
        meta.save(folder)
        me = try TrackWriter(url: folder.appendingPathComponent("me.caf"), startHost: startHost, allowSeconds: limit)
        them = try TrackWriter(url: folder.appendingPathComponent("them.caf"), startHost: startHost, allowSeconds: limit)

        recoverTracks(now: now)
        if mic == nil && sys == nil {
            throw NSError(domain: "Earshot", code: 2, userInfo: [NSLocalizedDescriptionKey: "no audio source could start"])
        }
        Log.info("recording started \(id) auto=\(auto) mic=\(mic != nil) callAudio=\(sys != nil)")
    }

    private var lastMicAttempt = Date.distantPast
    private var lastTapAttempt = Date.distantPast
    var micOff: Bool { mic == nil || CA.inputOff || me.recent.silentInput(since: started, now: Date()) }
    var callUnavailable: Bool { sys?.running != true }
    private var outputSince: Date?

    func check(now: Date, callers: [CallCandidate], audio: [AudioProc]) -> RecordingWatch.Action {
        let live = callers.contains { callerName == nil || $0.name == callerName }
        let playback = CallerPlayback(audio, caller: callerName)
        recoverTracks(now: now, callerPlaying: playback.playing)
        // When a joined meeting is visible its controls already protect it.
        // Use a process-only meter during dropouts, including a long mute.
        meter.follow(!live && watch.cutoff != nil ? playback.objects : [])
        let mixed = them.recent.audible
        let decision = watch.step(now: now, live: live, audible: max(me.recent.audible ?? started, mixed ?? started),
                                  callerSound: meter.lastSound)
        admit()
        return decision
    }

    func keepRecording() {
        watch.keep(Date())
        meter.stop()
        admit()
    }

    private func admit() {
        let seconds = watch.cutoff?.timeIntervalSince(started)
        me.allow(through: seconds)
        them.allow(through: seconds)
    }

    /// Retry independently. A device can disappear for several seconds during a route change.
    /// The global tap normally has no callbacks while nothing plays.
    private func recoverTracks(now: Date, callerPlaying: Bool = false) {
        let call = them.recent
        if callerPlaying {
            if outputSince == nil { outputSince = now }
        } else { outputSince = nil }
        let stalled = outputSince.map { now.timeIntervalSince(max($0, call.buffer ?? started, lastTapAttempt)) >= 15 } ?? false
        if now.timeIntervalSince(max(me.recent.buffer ?? .distantPast, lastMicAttempt)) >= 8 {
            lastMicAttempt = now
            mic?.stop()
            mic = nil
            let cap = MicCapture { [me] buf, t in me.append(buf, hostTime: t) }
            do { try cap.start(); mic = cap } catch { Log.info("mic capture failed: code \((error as NSError).code)") }
        }
        if callUnavailable || stalled, now.timeIntervalSince(lastTapAttempt) >= 8 {
            lastTapAttempt = now
            sys?.stop()
            sys = nil
            let cap = SystemAudioCapture { [them] buf, t in them.append(buf, hostTime: t) }
            do { try cap.start(); sys = cap } catch { Log.info("call audio capture failed: code \((error as NSError).code)") }
        }
    }

    func updateTitle(app: String, title: String?) {
        meta.app = app
        if let title { meta.title = title }
        meta.save(folder)
    }

    var bundleID: String? { meta.bundleID }
    var isBrowserCall: Bool {
        guard let b = meta.bundleID else { return false }
        return b.hasPrefix("com.apple.WebKit") || CallApps.browsers.contains { b.hasPrefix($0.prefix) }
    }

    /// Names read from the call window in one sample.
    func addRoster(_ names: Set<String>) {
        guard !names.isEmpty else { return }
        var r = meta.roster ?? [:]
        for n in names { r[n, default: 0] += 1 }
        // A long call with a busy window could collect a lot; keep the most frequent.
        if r.count > 80 { r = Dictionary(uniqueKeysWithValues: r.sorted { $0.value > $1.value }.prefix(60).map { ($0.key, $0.value) }) }
        meta.roster = r
        meta.save(folder)
    }

    /// Stops capture and closes files. Returns the folder for the pipeline.
    func stop() -> URL {
        mic?.stop()
        sys?.stop()
        meter.stop()
        let now = Date()
        // Include any caller samples received since the last timer tick.
        _ = watch.step(now: now, live: false, audible: now, callerSound: meter.lastSound)
        admit()
        me.close()
        them.close()
        meta.ended = min(now, watch.cutoff ?? now)
        meta.status = "recorded"
        meta.save(folder)
        Log.info("recording stopped \(meta.id) me=\(String(format: "%.0f", me.seconds))s peak=\(String(format: "%.3f", me.peakLevel)) them=\(String(format: "%.0f", them.seconds))s peak=\(String(format: "%.3f", them.peakLevel))")
        return folder
    }

    /// Stops and throws the recording away (Trash, so it can be recovered).
    func discard() {
        _ = stop()
        meta.status = "discarded"
        meta.save(folder)
        try? FileManager.default.trashItem(at: folder, resultingItemURL: nil)
        Log.info("recording discarded \(meta.id)")
    }
}
