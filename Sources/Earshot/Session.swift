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
    var notesAttempts: Int?
    var roster: [String: Int]?           // names seen in the call window -> how many samples showed them
    var speakerNames: [String: String]?  // "Speaker 2" -> "Maya", from the notes model
    var notesDoc: String?      // shareable Claude Doc: nil, done, failed or mismatch (link lives in the transcript)
    var notesDocAttempts: Int?

    static func load(_ folder: URL) -> SessionMeta? {
        guard let data = try? Data(contentsOf: folder.appendingPathComponent("session.json")) else { return nil }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        return try? dec.decode(SessionMeta.self, from: data)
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
    var label: String { meta.title.map { "\(meta.app): \($0)" } ?? meta.app }
    var isAuto: Bool { meta.auto }

    init(app: String, title: String?, bundleID: String?, auto: Bool) throws {
        Paths.ensure()
        let now = Date()
        let startHost = mach_absolute_time()
        let id = Fmt.sessionID(now) + "-" + UUID().uuidString.prefix(4).lowercased()
        folder = Paths.audio.appendingPathComponent(id)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        meta = SessionMeta(id: id, app: app, title: title, bundleID: bundleID, auto: auto,
                           started: now, ended: nil, status: "recording", transcript: nil, attempts: nil, notes: nil, notesAttempts: nil,
                           roster: nil, speakerNames: nil)
        meta.save(folder)
        me = try TrackWriter(url: folder.appendingPathComponent("me.caf"), startHost: startHost)
        them = try TrackWriter(url: folder.appendingPathComponent("them.caf"), startHost: startHost)

        let micCap = MicCapture { [me] buf, t in me.append(buf, hostTime: t) }
        do { try micCap.start(); mic = micCap } catch { Log.info("mic capture failed: \(error)") }

        let sysCap = SystemAudioCapture { [them] buf, t in them.append(buf, hostTime: t) }
        do { try sysCap.start(); sys = sysCap } catch { Log.info("call audio capture failed: \(error)") }

        if mic == nil && sys == nil {
            throw NSError(domain: "Earshot", code: 2, userInfo: [NSLocalizedDescriptionKey: "no audio source could start"])
        }
        Log.info("recording started \(id) app=\(app) title=\(title ?? "-") auto=\(auto) mic=\(mic != nil) callAudio=\(sys != nil)")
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
        me.close()
        them.close()
        meta.ended = Date()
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
