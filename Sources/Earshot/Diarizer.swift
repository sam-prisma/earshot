import FluidAudio
import Foundation

/// Splits the call-audio track (everyone but you) into Speaker 1, 2, 3... on this Mac.
/// FluidAudio's offline pipeline: pyannote segmentation, WeSpeaker embeddings, VBx clustering, all Core ML.
/// The models (about 30 MB) download once from Hugging Face into ~/Library/Application Support/FluidAudio.
/// Never fatal: any failure leaves the track as one "Them" speaker, like before.
enum Diarizer {
    struct Turn { var start: Double; var end: Double; var speaker: String }

    static var enabled: Bool { Settings.d.object(forKey: "diarize") as? Bool ?? true }

    /// Downloads and compiles the models if needed (onboarding and Check Permissions).
    static func prepare() async throws {
        try await OfflineDiarizerManager(config: OfflineDiarizerConfig()).prepareModels()
    }

    /// Who spoke when, plus one voice embedding (256 numbers) per speaker for matching voices across tracks.
    struct Result { var turns: [Turn]; var voices: [String: [Float]] }

    /// Who spoke when on one audio file. Speaker ids are the clustering's own (renumbered later).
    static func turns(url: URL) async throws -> [Turn] { try await analyze(url: url).turns }

    private static func manager() async throws -> OfflineDiarizerManager {
        var cfg = OfflineDiarizerConfig()
        cfg.postProcessing.exclusiveSegments = true   // one speaker at a time, so each word gets exactly one
        cfg.segmentation.batchSize = 8                // about 100 MB peak instead of 400, same output
        let m = OfflineDiarizerManager(config: cfg)
        try await m.prepareModels()
        return m
    }

    static func analyze(url: URL) async throws -> Result {
        result(try await manager().process(url))
    }

    /// Your mic with every moment someone on the call is talking silenced, so their voices coming out of your
    /// speakers can't be mistaken for you or merged with you. What is left is you and anyone in the room.
    static func analyzeMic(url: URL, silence: [Turn], pad: Double = 0.3) async throws -> Result {
        var samples = try AudioConverter().resampleAudioFile(url)
        let rate = 16_000.0
        for t in silence {
            let a = max(0, Int((t.start - pad) * rate)), b = min(samples.count, Int((t.end + pad) * rate))
            if a < b { for i in a..<b { samples[i] = 0 } }
        }
        return result(try await manager().process(audio: samples))
    }

    static func inside(_ t: Double, _ turns: [Turn], pad: Double = 0.3) -> Bool {
        turns.contains { t >= $0.start - pad && t <= $0.end + pad }
    }

    private static func result(_ result: DiarizationResult) -> Result {
        let turns = result.segments
            .map { Turn(start: Double($0.startTimeSeconds), end: Double($0.endTimeSeconds), speaker: $0.speakerId) }
            .sorted { $0.start < $1.start }
        return Result(turns: turns, voices: result.speakerDatabase ?? [:])
    }

    static func talkTime(_ turns: [Turn]) -> [String: Double] {
        var t: [String: Double] = [:]
        for x in turns { t[x.speaker, default: 0] += x.end - x.start }
        return t
    }

    static func cosine(_ a: [Float], _ b: [Float]) -> Float {
        guard a.count == b.count, !a.isEmpty else { return 0 }
        var d: Float = 0, na: Float = 0, nb: Float = 0
        for i in 0..<a.count { d += a[i] * b[i]; na += a[i] * a[i]; nb += b[i] * b[i] }
        return d / ((na * nb).squareRoot() + 1e-9)
    }

    /// Same person on two tracks scored 0.82 to 0.91 in tests; different people mostly under 0.45.
    static let sameVoice: Float = 0.7

    /// Picks you among the voices left on your silenced mic: the one matching your saved voice if it is heard
    /// clearly, else the one that talks most. Voices that still match someone on the call (residue at the
    /// edges of their turns) count as you too, so your words are never handed to someone else.
    struct MicVoices { var owner: String?; var echo: Set<String>; var others: [String]; var ownerMatch: Float? }

    static let ownerMatchMin: Float = 0.6

    static func classifyMic(talk: [String: Double], voices: [String: [Float]], remote: [String: [Float]], owner voiceprint: [Float]?) -> MicVoices {
        let echo = Set(voices.compactMap { id, v in remote.values.contains { cosine(v, $0) >= sameVoice } ? id : nil })
        let left = talk.keys.filter { !echo.contains($0) }.sorted { (talk[$0] ?? 0) > (talk[$1] ?? 0) }
        guard !left.isEmpty else { return MicVoices(owner: nil, echo: echo, others: [], ownerMatch: nil) }
        var owner = left[0], match: Float? = nil
        if let vp = voiceprint {
            let scored = left.compactMap { id in voices[id].map { (id, cosine($0, vp)) } }.sorted { $0.1 > $1.1 }
            if let best = scored.first, best.1 >= ownerMatchMin { owner = best.0; match = best.1 }
        }
        return MicVoices(owner: owner, echo: echo, others: left.filter { $0 != owner }, ownerMatch: match)
    }

    /// Mic words with a speaker id: words said while the call was talking (silenced, so unlabelled) and words
    /// from echo voices go to you; the rest keep the voice the mic analysis heard.
    static func assignMic(words: [Transcriber.Word], turns: [Turn], remoteTurns: [Turn], owner: String, echo: Set<String>) -> [(Transcriber.Word, String)] {
        let base = turns.isEmpty ? words.map { ($0, owner) } : assign(words: words, turns: turns)
        return base.map { w, id in
            let mid = (w.start + w.end) / 2
            if echo.contains(id) || inside(mid, remoteTurns) { return (w, owner) }
            return (w, id)
        }
    }

    /// `names` gives fixed labels for some speaker ids (you on the mic); `drop` removes ids entirely (speaker bleed);
    /// the rest become "Speaker N" counting from `firstNumber`.
    static func label(words: [Transcriber.Word], turns: [Turn], fixes: [(heard: String, meant: String)],
                      names fixed: [String: String] = [:], drop: Set<String> = [], firstNumber: Int = 1) -> (segments: [Segment], speakers: Int) {
        let (segs, _) = labelWithIDs(assign(words: words, turns: turns), fixes: fixes, names: fixed, drop: drop, firstNumber: firstNumber)
        return (segs, Set(segs.map(\.speaker)).count)
    }

    /// Each word with the speaker id whose turn covers it.
    static func assign(words: [Transcriber.Word], turns: [Turn]) -> [(Transcriber.Word, String)] {
        guard !words.isEmpty, !turns.isEmpty else { return [] }
        var idx = 0
        var prev: String?
        var assigned: [(Transcriber.Word, String)] = []
        for w in words {
            let mid = (w.start + w.end) / 2
            while idx + 1 < turns.count && turns[idx].end < mid { idx += 1 }
            var best: String? = nil
            var bestDist = Double.infinity
            for j in max(0, idx - 1)...min(turns.count - 1, idx + 1) {
                let t = turns[j]
                let d = mid < t.start ? t.start - mid : (mid > t.end ? mid - t.end : 0)
                if d < bestDist { bestDist = d; best = t.speaker }
            }
            let who = bestDist <= 3 ? best! : (prev ?? best!)
            assigned.append((w, who))
            prev = who
        }
        return assigned
    }

    /// Groups assigned words into labelled segments. Returns the id -> label map too.
    static func labelWithIDs(_ assigned: [(Transcriber.Word, String)], fixes: [(heard: String, meant: String)],
                             names fixed: [String: String] = [:], drop: Set<String> = [], firstNumber: Int = 1) -> ([Segment], [String: String]) {
        // Renumber by first appearance: the first remote voice is Speaker 1.
        var names = fixed
        var next = firstNumber
        for (_, s) in assigned where names[s] == nil && !drop.contains(s) { names[s] = "Speaker \(next)"; next += 1 }

        var out: [Segment] = []
        for (w, s) in assigned where !drop.contains(s) {
            let label = names[s]!
            if var last = out.last, last.speaker == label, w.start - last.end < 1.0 {
                last.text += w.text
                last.end = max(last.end, w.end)
                out[out.count - 1] = last
            } else {
                out.append(Segment(start: w.start, end: w.end, text: w.text, speaker: label))
            }
        }
        out = out.compactMap { s in
            var s = s
            s.text = Vocabulary.applyFixes(s.text, fixes).trimmingCharacters(in: .whitespacesAndNewlines)
            while s.text.contains("  ") { s.text = s.text.replacingOccurrences(of: "  ", with: " ") }
            return s.text.isEmpty ? nil : s
        }
        return (out, names)
    }
}
