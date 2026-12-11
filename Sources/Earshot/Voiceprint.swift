import AVFAudio
import Foundation

/// Your saved voice: one averaged voice embedding, so Earshot can tell you apart from other people in the room
/// on your own microphone. Stored next to your transcripts (never uploaded). Set it with Learn My Voice, and it
/// also refines itself after calls where your voice is clearly identified.
enum Voiceprint {
    struct Saved: Codable { var embedding: [Float]; var samples: Int; var updated: Date }

    static var url: URL { Paths.root.appendingPathComponent(".voiceprint.json") }

    static func load() -> Saved? {
        guard let d = try? Data(contentsOf: url) else { return nil }
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        return try? dec.decode(Saved.self, from: d)
    }

    static var exists: Bool { load() != nil }

    static func save(_ s: Saved) {
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601
        if let d = try? enc.encode(s) { try? d.write(to: url, options: .atomic) }
    }

    static func forget() { try? FileManager.default.removeItem(at: url) }

    /// Blends a new embedding in. An explicit Learn My Voice counts as several samples; calls count as one each,
    /// capped so a voiceprint keeps adapting slowly.
    static func add(_ e: [Float], weight: Int = 1) {
        guard !e.isEmpty else { return }
        guard var s = load(), s.embedding.count == e.count else {
            save(Saved(embedding: normalized(e), samples: weight, updated: Date())); return
        }
        let n = Float(min(s.samples, 20)), w = Float(weight)
        s.embedding = normalized(zip(s.embedding, normalized(e)).map { ($0 * n + $1 * w) / (n + w) })
        s.samples += weight
        s.updated = Date()
        save(s)
    }

    private static func normalized(_ v: [Float]) -> [Float] {
        let n = v.reduce(0) { $0 + $1 * $1 }.squareRoot()
        return n > 0 ? v.map { $0 / n } : v
    }

    /// Learn My Voice: the main voice in a short recording of you reading aloud.
    static func learn(from url: URL) async throws -> Float {
        let r = try await Diarizer.analyze(url: url)
        let talk = Diarizer.talkTime(r.turns)
        guard let (id, secs) = talk.max(by: { $0.value < $1.value }), secs >= 6, let e = r.voices[id] else {
            throw NotesError("Not enough speech heard. Read the whole paragraph in a normal voice and try again.")
        }
        let before = load()?.embedding
        add(e, weight: 5)
        Log.info(String(format: "voiceprint learned from %.0fs of speech%@", secs,
                        before.map { String(format: ", %.2f match with the old one", Diarizer.cosine($0, e)) } ?? ""))
        return Float(secs)
    }

    /// Records the mic to a file until stopped (used by Learn My Voice).
    final class Recorder {
        private var recorder: AVAudioRecorder?
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("earshot-voice-\(UUID().uuidString.prefix(6)).caf")

        func start() throws {
            let settings: [String: Any] = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 16_000,
                                           AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 16,
                                           AVLinearPCMIsFloatKey: false]
            let r = try AVAudioRecorder(url: url, settings: settings)
            guard r.record() else { throw NotesError("The microphone could not start.") }
            recorder = r
        }

        func stop() { recorder?.stop(); recorder = nil }
        func cleanUp() { try? FileManager.default.removeItem(at: url) }
    }

    static let readingText = """
    Earshot is learning my voice so it can tell me apart from other people in the room. \
    I'll read this at my normal pace. Next week we review the launch plan, confirm the budget \
    and agree on who sends the final files, the timeline and the notes to everyone on the call.
    """
}
