import FluidAudio
import Foundation

/// On-device transcription with NVIDIA's Parakeet TDT v2 (English) on Core ML, through FluidAudio.
/// In side-by-side tests on real calls it heard trade words Apple's engine missed ("renderings", "step files",
/// "planogram") and ran about 4 times faster. The model (about 450 MB) downloads once into
/// ~/Library/Application Support/FluidAudio/Models. Any failure falls back to Apple's engine.
actor Parakeet {
    static let shared = Parakeet()
    static let rate = 16_000

    private var manager: AsrManager?

    /// Downloads (first time only) and loads the model.
    func prepare() async throws -> AsrManager {
        if let manager { return manager }
        let models = try await AsrModels.downloadAndLoad(version: .v2)
        let m = AsrManager(config: .default)
        try await m.loadModels(models)
        manager = m
        return m
    }

    /// Words with their times for 16 kHz mono samples.
    /// The audio is cut at quiet moments into pieces of at most 14 s, each decoded on its own. Decoding a whole
    /// call in one pass uses overlapping windows, and in testing a 13 s sentence was lost at a window seam.
    func words(samples: [Float]) async throws -> [Transcriber.Word] {
        let m = try await prepare()
        var out: [Transcriber.Word] = []
        for (a, b) in Self.pieces(samples) {
            var piece = Array(samples[a..<b])
            let minimum = Self.rate + Self.rate / 2
            if piece.count < minimum { piece += [Float](repeating: 0, count: minimum - piece.count) }
            var state = TdtDecoderState.make()
            let r = try await m.transcribe(piece, decoderState: &state)
            let offset = Double(a) / Double(Self.rate)
            out += Self.words(from: r.tokenTimings ?? [], offset: offset, limit: Double(b) / Double(Self.rate))
        }
        return out
    }

    /// Turns subword tokens (" ren", "der", "ings", ","; older models mark a word start with "▁") into words with a
    /// leading space, like Apple's runs.
    static func words(from tokens: [TokenTiming], offset: Double, limit: Double) -> [Transcriber.Word] {
        var out: [Transcriber.Word] = []
        var pending = true   // a lone space token: the next token starts a word
        for t in tokens {
            let raw = t.token.replacingOccurrences(of: "▁", with: " ")
            let startsWord = pending || raw.hasPrefix(" ")
            let text = raw.trimmingCharacters(in: .whitespaces)
            if text.isEmpty { pending = true; continue }
            pending = false
            let start = offset + t.startTime, end = min(limit, offset + max(t.endTime, t.startTime))
            if startsWord {
                out.append(Transcriber.Word(start: start, end: end, text: " " + text))
            } else {
                out[out.count - 1].text += text
                out[out.count - 1].end = max(out[out.count - 1].end, end)
            }
        }
        return out
    }

    /// Cut points: each piece ends at the quietest 0.2 s between 6 and 14 s into it. Silent pieces are skipped
    /// (a model fed pure silence can invent words, and the mic track has long silenced stretches).
    static func pieces(_ s: [Float]) -> [(Int, Int)] {
        let frame = rate / 50   // 20 ms
        let n = s.count / frame
        guard n > 0 else { return [] }
        var energy = [Float](repeating: 0, count: n)
        for i in 0..<n {
            var e: Float = 0
            for j in (i * frame)..<((i + 1) * frame) { e += s[j] * s[j] }
            energy[i] = e / Float(frame)
        }
        // 0.2 s moving average, so a cut lands in a real pause, not between two syllables.
        var smooth = [Float](repeating: 0, count: n)
        var acc: Float = 0
        for i in 0..<n {
            acc += energy[i]
            if i >= 10 { acc -= energy[i - 10] }
            smooth[i] = acc / Float(min(i + 1, 10))
        }
        let minLen = 6 * 50, maxLen = 14 * 50
        var out: [(Int, Int)] = []
        var start = 0
        while start < n {
            var end = n
            if n - start > maxLen {
                var best = start + minLen
                for i in (start + minLen)..<(start + maxLen) where smooth[i] < smooth[best] { best = i }
                end = best - 5   // middle of the quiet 0.2 s window
            }
            let peak = energy[start..<end].max() ?? 0
            if peak > 1e-6 { out.append((start * frame, min(s.count, end * frame))) }   // about -60 dB
            start = end
        }
        return out
    }
}
