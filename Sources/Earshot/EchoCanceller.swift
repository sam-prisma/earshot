import Accelerate
import CEarshotAEC
import Foundation

/// Removes the call from your mic track after the call. On speakers your mic hears everyone on the call a few
/// tens of milliseconds after the call track has them, so their words used to land under your name.
/// The call track is the reference: an echo canceller learns how your room changes it and subtracts it.
/// Runs only when there is echo to remove (headphones leave the mic untouched), and the pipeline keeps the
/// original if the cleaned track loses too much of your own speech.
enum EchoCanceller {
    static let rate = 16_000
    static var enabled: Bool { Settings.d.object(forKey: "echoCancel") as? Bool ?? true }

    struct Result {
        var samples: [Float]
        var delayMs: Int
        var reductionDB: Double
        var summary: String { String(format: "echo removed from mic (call heard %d ms late, %.0f dB quieter)", delayMs, reductionDB) }
    }

    /// nil when the mic doesn't hear the call (headphones) or nothing could be removed.
    static func clean(mic: [Float], call: [Float]) -> Result? {
        let n = min(mic.count, call.count)
        guard n > rate * 10 else { return nil }
        guard let coarse = delaySamples(mic: mic, call: call, n: n) else { return nil }
        let delay = refine(mic: mic, call: call, n: n, around: coarse)
        guard let out = EchoCore.process(mic: Array(mic[0..<n]), call: Array(call[0..<n]), delay: delay) else { return nil }
        let db = reduction(mic: mic, cleaned: out, call: call, delay: delay, n: n)
        guard db >= 10 else {   // 12/10 room call: 6 dB off, no fewer duplicated lines, so marginal calls keep the original
            Log.info(String(format: "echo: only %.1f dB removed, keeping the original mic", db))
            return nil
        }
        return Result(samples: out + mic.dropFirst(n), delayMs: delay * 1000 / rate, reductionDB: db)
    }

    /// How late the call reaches the mic, from 10 ms loudness envelopes (0 to 800 ms, which covers Bluetooth).
    /// nil when the envelopes don't line up at any lag: the mic isn't hearing the call.
    static func delaySamples(mic: [Float], call: [Float], n: Int) -> Int? {
        let hop = rate / 100
        let frames = n / hop
        func env(_ s: [Float]) -> [Float] {
            (0..<frames).map { f in
                var e: Float = 0
                for j in (f * hop)..<((f + 1) * hop) { e += s[j] * s[j] }
                return log10(e / Float(hop) + 1e-9)
            }
        }
        let m = env(mic), c = env(call)
        func corr(_ lag: Int) -> Double {
            var sxy = 0.0, sx = 0.0, sy = 0.0, sxx = 0.0, syy = 0.0, k = 0.0
            for i in stride(from: 0, to: frames - lag, by: 1) where c[i] > -5 {   // only where the call is audible
                let x = Double(c[i]), y = Double(m[i + lag])
                sxy += x * y; sx += x; sy += y; sxx += x * x; syy += y * y; k += 1
            }
            guard k > 200 else { return 0 }
            let cov = sxy / k - sx / k * sy / k, vx = sxx / k - sx * sx / (k * k), vy = syy / k - sy * sy / (k * k)
            return vx > 0 && vy > 0 ? cov / (vx * vy).squareRoot() : 0
        }
        var best = 0, bestC = 0.0
        for lag in 0...80 { let r = corr(lag); if r > bestC { bestC = r; best = lag } }
        Log.info(String(format: "echo: mic follows the call by %d ms (match %.2f)", best * 10, bestC))
        return bestC >= 0.3 ? best * hop : nil
    }

    /// Exact delay to the sample, within 15 ms of the coarse one: correlation over the 12 loudest 2 s stretches
    /// of the call. The canceller is sensitive to this (testing: 47 ms right removed the echo; 0 or 100 ms left lots).
    static func refine(mic: [Float], call: [Float], n: Int, around coarse: Int) -> Int {
        let win = rate * 2, span = rate * 15 / 1000
        var stretches: [(Int, Float)] = []
        var s = 0
        while s + win + coarse + span < n {
            var e: Float = 0
            call.withUnsafeBufferPointer { vDSP_svesq($0.baseAddress! + s, 1, &e, vDSP_Length(win)) }
            stretches.append((s, e))
            s += win
        }
        let top = stretches.sorted { $0.1 > $1.1 }.prefix(12).map(\.0)
        guard !top.isEmpty else { return coarse }
        var best = coarse, bestScore: Float = -1
        for lag in max(0, coarse - span)...(coarse + span) {
            var score: Float = 0
            for start in top {
                var dot: Float = 0
                mic.withUnsafeBufferPointer { m in call.withUnsafeBufferPointer { c in
                    vDSP_dotpr(c.baseAddress! + start, 1, m.baseAddress! + start + lag, 1, &dot, vDSP_Length(win))
                } }
                score += abs(dot)
            }
            if score > bestScore { bestScore = score; best = lag }
        }
        return best
    }

    /// Median drop in mic loudness while the call is loud, in dB.
    static func reduction(mic: [Float], cleaned: [Float], call: [Float], delay: Int, n: Int) -> Double {
        let hop = rate / 10
        var drops: [Double] = []
        var callE: [(Int, Float)] = []
        for f in 0..<((n - delay) / hop) {
            var e: Float = 0
            for j in (f * hop)..<((f + 1) * hop) { e += call[j] * call[j] }
            callE.append((f, e))
        }
        guard !callE.isEmpty else { return 0 }
        let loud = callE.map(\.1).sorted()[callE.count * 7 / 10]
        for (f, e) in callE where e >= loud && e > 0 {
            var a: Float = 0, b: Float = 0
            for j in (f * hop + delay)..<((f + 1) * hop + delay) { a += mic[j] * mic[j]; b += cleaned[j] * cleaned[j] }
            if a > 0 { drops.append(10 * log10(Double(a) / Double(max(b, 1e-12)))) }
        }
        guard !drops.isEmpty else { return 0 }
        return drops.sorted()[drops.count / 2]
    }

    /// Share of your own speech the cleaned mic kept. "Your own" = runs of 8+ words on the original mic that
    /// never appear on the call track; each must still be there (as 3-word sequences) after cleaning.
    static func keptShare(original: [Transcriber.Word], cleaned: [Transcriber.Word], call: [Transcriber.Word]) -> Double {
        func norm(_ w: [Transcriber.Word]) -> [String] {
            w.map { $0.text.lowercased().filter { $0.isLetter || $0.isNumber || $0 == "'" } }.filter { !$0.isEmpty }
        }
        func grams(_ w: [String]) -> Set<String> {
            w.count < 3 ? [] : Set((0..<(w.count - 2)).map { w[$0] + " " + w[$0 + 1] + " " + w[$0 + 2] })
        }
        let o = norm(original), c = norm(cleaned), callGrams = grams(norm(call)), cleanGrams = grams(c)
        guard o.count >= 3 else { return 1 }
        var onCall = [Bool](repeating: false, count: o.count)
        for i in 0..<(o.count - 2) where callGrams.contains(o[i] + " " + o[i + 1] + " " + o[i + 2]) {
            onCall[i] = true; onCall[i + 1] = true; onCall[i + 2] = true
        }
        var total = 0, kept = 0, i = 0
        while i < o.count {
            var j = i
            while j < o.count && !onCall[j] { j += 1 }
            if j - i >= 8 {
                var hit = Set<Int>()
                for k in i..<(j - 2) where cleanGrams.contains(o[k] + " " + o[k + 1] + " " + o[k + 2]) { hit.formUnion([k, k + 1, k + 2]) }
                total += j - i; kept += hit.count
            }
            i = max(j, i + 1)
        }
        return total == 0 ? 1 : Double(kept) / Double(total)
    }
}

/// WebRTC's echo canceller (extended filter, moderate residual suppression) over the whole track, 10 ms at a time.
enum EchoCore {
    static func process(mic: [Float], call: [Float], delay: Int) -> [Float]? {
        let n = min(mic.count, call.count)
        func pcm(_ x: [Float]) -> [Int16] { x.prefix(n).map { Int16(max(-1, min(1, $0)) * 32767) } }
        let m = pcm(mic), c = pcm(call)
        var out = [Int16](repeating: 0, count: n)
        let status = earshot_aec_process(m, c, n, delay, 160, 4096, 1, &out)
        guard status == 0 else { Log.info("echo canceller failed (\(status)), keeping the original mic"); return nil }
        return out.map { Float($0) / 32767 }
    }
}
