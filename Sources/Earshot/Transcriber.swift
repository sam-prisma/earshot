import AVFAudio
import CoreMedia
import FluidAudio
import Foundation
import Speech

struct Segment: Codable {
    var start: Double
    var end: Double
    var text: String
    var speaker: String
    var source: String?
}

/// On-device transcription. Parakeet by default (see Parakeet.swift); Apple's SpeechAnalyzer as the fallback
/// and for anyone who picks it in Settings > General. Apple needs no download; macOS manages its language asset.
enum Transcriber {
    /// "parakeet" or "apple".
    static var engine: String {
        // Parakeet v2 is English only.
        Settings.locale.hasPrefix("en") ? (Settings.d.string(forKey: "speechEngine") ?? "parakeet") : "apple"
    }

    static func locale() async -> Locale {
        await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: Settings.locale)) ?? Locale(identifier: "en-US")
    }

    private static func module(_ locale: Locale) -> SpeechTranscriber {
        SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [], attributeOptions: [.audioTimeRange])
    }

    /// Downloads the language model once if macOS doesn't have it yet.
    static func ensureAssets() async throws {
        let t = module(await locale())
        if let request = try await AssetInventory.assetInstallationRequest(supporting: [t]) {
            Log.info("downloading speech model for \(Settings.locale)")
            try await request.downloadAndInstall()
            Log.info("speech model installed")
        }
    }

    static func transcribe(url: URL, speaker: String) async throws -> [Segment] {
        try await transcribeWithWords(url: url, speaker: speaker).segments
    }

    /// One recognized word (a run of the result text) with its own time range.
    struct Word { var start: Double; var end: Double; var text: String }

    /// Segments (one per recognizer result) plus every word with its time, for splitting by speaker.
    static func transcribeWithWords(url: URL, speaker: String) async throws -> (segments: [Segment], words: [Word]) {
        guard FileManager.default.fileExists(atPath: url.path) else { return ([], []) }
        if engine == "parakeet" {
            do {
                return try await transcribeWithWords(samples: AudioConverter().resampleAudioFile(url), speaker: speaker)
            } catch {
                Log.info("Parakeet failed, using Apple's engine for this track: code \((error as NSError).code)")
            }
        }
        return try await appleWords(url: url, speaker: speaker)
    }

    /// Parakeet on 16 kHz samples (used for the echo-cleaned mic, which never exists as a file).
    static func transcribeWithWords(samples: [Float], speaker: String) async throws -> (segments: [Segment], words: [Word]) {
        guard samples.count > 16_000 else { return ([], []) }
        let words = try await Parakeet.shared.words(samples: samples)
        return (segments(words, speaker: speaker), words)
    }

    /// One segment per sentence (or per pause of a second or more), with vocabulary fixes applied.
    static func segments(_ words: [Word], speaker: String) -> [Segment] {
        let fixes = Vocabulary.load().fixes
        var out: [Segment] = []
        var open = false
        for w in words {
            if open, var last = out.last, w.start - last.end < 1.0 {
                last.text += w.text
                last.end = max(last.end, w.end)
                out[out.count - 1] = last
            } else {
                out.append(Segment(start: w.start, end: w.end, text: w.text, speaker: speaker))
            }
            let t = w.text.trimmingCharacters(in: .whitespaces)
            open = !(t.hasSuffix(".") || t.hasSuffix("?") || t.hasSuffix("!"))
        }
        return out.compactMap { s in
            var s = s
            s.text = Vocabulary.applyFixes(s.text, fixes).trimmingCharacters(in: .whitespacesAndNewlines)
            while s.text.contains("  ") { s.text = s.text.replacingOccurrences(of: "  ", with: " ") }
            return s.text.isEmpty ? nil : s
        }
    }

    private static func appleWords(url: URL, speaker: String) async throws -> (segments: [Segment], words: [Word]) {
        let file = try AVAudioFile(forReading: url)
        guard file.length > AVAudioFramePosition(file.processingFormat.sampleRate) else { return ([], []) }   // under 1 s

        try await ensureAssets()
        let t = module(await locale())
        let analyzer = SpeechAnalyzer(modules: [t])
        // No contextualStrings: tested 2026-12-11, SpeechTranscriber gives identical output with or without them.
        let vocab = Vocabulary.load()
        let collector = Task { () -> ([Segment], [Word]) in
            var out: [Segment] = []
            var words: [Word] = []
            for try await r in t.results {
                let text = Vocabulary.applyFixes(String(r.text.characters), vocab.fixes).trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { continue }
                let start = r.range.start.isNumeric ? r.range.start.seconds : (out.last?.end ?? 0)
                let end = r.range.end.isNumeric ? r.range.end.seconds : start
                out.append(Segment(start: start, end: end, text: text, speaker: speaker))
                // Word runs keep their raw text; vocabulary fixes are applied after regrouping by speaker.
                var first = true
                for run in r.text.runs {
                    var w = String(r.text[run.range].characters)
                    if first, !words.isEmpty, !w.hasPrefix(" ") { w = " " + w }   // results don't always start with a space
                    first = false
                    if let tr = run.audioTimeRange, tr.start.isNumeric, tr.end.isNumeric {
                        words.append(Word(start: tr.start.seconds, end: tr.end.seconds, text: w))
                    } else {
                        let at = words.last?.end ?? start
                        words.append(Word(start: at, end: at, text: w))
                    }
                }
            }
            return (out, words)
        }
        if let last = try await analyzer.analyzeSequence(from: file) {
            try await analyzer.finalizeAndFinish(through: last)
        } else {
            await analyzer.cancelAndFinishNow()
        }
        return try await collector.value
    }
}
