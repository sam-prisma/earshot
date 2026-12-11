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
        var original: [Float] = []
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
        // Your own voice while the call is silent must come through untouched (the canceller has nothing to remove
        // then). If it got much quieter, the cleanup is eating your speech: keep the original.
        let own = ownSpeech(mic: mic, cleaned: out, call: call, delay: delay, n: n)
        if own.seconds >= 10 && own.changeDB < -6 {
            Log.info(String(format: "echo: your own voice came out %.1f dB quieter (%.0fs measured), keeping the original mic", -own.changeDB, own.seconds))
            return nil
        }
        Log.info(String(format: "echo: your own voice changed %.1f dB over %.0fs where the call was silent", own.changeDB, own.seconds))
        return Result(samples: out + mic.dropFirst(n), original: mic, delayMs: delay * 1000 / rate, reductionDB: db)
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

    /// Median loudness change of the mic where it is clearly louder than its noise floor and the call has been
    /// silent for 0.3 s either side: that is you (or someone in your room), with no echo to remove.
    static func ownSpeech(mic: [Float], cleaned: [Float], call: [Float], delay: Int, n: Int) -> (changeDB: Double, seconds: Double) {
        let hop = rate / 50
        let frames = n / hop
        func energy(_ s: [Float], _ f: Int) -> Float {
            var e: Float = 0
            s.withUnsafeBufferPointer { vDSP_svesq($0.baseAddress! + f * hop, 1, &e, vDSP_Length(hop)) }
            return e / Float(hop)
        }
        let m = (0..<frames).map { energy(mic, $0) }, c = (0..<frames).map { energy(cleaned, $0) }, k = (0..<frames).map { energy(call, $0) }
        func floor(_ x: [Float]) -> Float { let nz = x.filter { $0 > 0 }.sorted(); return nz.isEmpty ? 0 : nz[nz.count / 10] }
        let micFloor = floor(m), callFloor = floor(k)
        let d = delay / hop, span = 15
        var changes: [Double] = []
        for j in 0..<frames where m[j] > micFloor * 30 && m[j] > 1e-7 {
            let a = j - d - span, b = j - d + span
            guard a >= 0, b < frames else { continue }
            var quiet = true
            for i in a...b where k[i] > callFloor * 4 + 1e-9 { quiet = false; break }
            if quiet { changes.append(10 * log10(Double(max(c[j], 1e-12)) / Double(m[j]))) }
        }
        guard !changes.isEmpty else { return (0, 0) }
        return (changes.sorted()[changes.count / 2], Double(changes.count) * Double(hop) / Double(rate))
    }

    /// Drops words that are leftover echo: where cleaning made the mic more than 20 dB quieter, what remains is a
    /// faint trace of the call, which the engine turns into garbled words. You talking stays within a few dB.
    static func dropResidue(_ words: [Transcriber.Word], in r: Result) -> [Transcriber.Word] {
        guard !r.original.isEmpty else { return words }
        func energy(_ s: [Float], _ a: Int, _ b: Int) -> Float {
            guard b > a else { return 0 }
            var e: Float = 0
            s.withUnsafeBufferPointer { vDSP_svesq($0.baseAddress! + a, 1, &e, vDSP_Length(b - a)) }
            return e
        }
        let n = min(r.samples.count, r.original.count)
        return words.filter { w in
            let a = max(0, min(n, Int(w.start * Double(rate)))), b = max(a, min(n, Int(max(w.end, w.start + 0.2) * Double(rate))))
            let before = energy(r.original, a, b), after = energy(r.samples, a, b)
            return before <= 0 || 10 * log10(Double(max(after, 1e-12)) / Double(before)) > -20
        }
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
