import AVFAudio
import CoreMedia
import Foundation
import Speech

struct Segment: Codable {
    var start: Double
    var end: Double
    var text: String
    var speaker: String
}

/// On-device transcription with Apple's SpeechAnalyzer. No model to bundle; macOS manages the language asset.
enum Transcriber {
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
        let file = try AVAudioFile(forReading: url)
        guard file.length > AVAudioFramePosition(file.processingFormat.sampleRate) else { return ([], []) }   // under 1 s

        try await ensureAssets()
        let t = module(await locale())
        let analyzer = SpeechAnalyzer(modules: [t])
        let vocab = Vocabulary.load()
        if !vocab.terms.isEmpty {
            let ctx = AnalysisContext()
            ctx.contextualStrings[.general] = Array(vocab.terms.prefix(300))
            do { try await analyzer.setContext(ctx) } catch { Log.info("vocabulary hints not applied: \(error)") }
        }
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
