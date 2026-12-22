import AVFAudio
import FluidAudio
import Foundation

/// After a call: transcribe both tracks, merge them into one Markdown transcript, compress the audio.
/// Jobs run strictly one after another (a task chain, since actor methods can interleave at awaits),
/// so back-to-back calls queue instead of fighting for the CPU.
actor Pipeline {
    static let shared = Pipeline()
    static let maxAttempts = 3

    typealias Transcribe = (URL, String) async throws -> (segments: [Segment], words: [Transcriber.Word])
    typealias Generate = (URL, [String: Int]?, [String: String]?) async throws -> MeetingNotes
    typealias Publish = (String, String, String) async throws -> NotesDoc.Published
    private let transcribe: Transcribe
    private let generate: Generate?
    private let publish: Publish
    private let arrive: @MainActor (NotesArrival) -> Void
    private var fresh: [URL: WhenReady] = [:]
    private let trash: (URL) throws -> Void

    init(transcribe: @escaping Transcribe = Transcriber.transcribeWithWords(url:speaker:),
         generate: Generate? = nil, publish: @escaping Publish = NotesDoc.publish,
         arrive: @escaping @MainActor (NotesArrival) -> Void = { NotesArrival.enqueue($0) },
         trash: @escaping (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }) {
        self.transcribe = transcribe
        self.generate = generate
        self.publish = publish
        self.arrive = arrive
        self.trash = trash
    }

    private var tail: Task<Void, Never>?
    // Keep duplicate clicks together, but allow a Doc to wait behind a pending notes rewrite.
    private struct Work: Hashable {
        let path: String
        let makeDoc: Bool
    }
    private var queued = Set<Work>()
    var hasWork: Bool { !queued.isEmpty }

    private func busy(_ folder: URL) -> Bool {
        let path = folder.standardizedFileURL.path
        return queued.contains { $0.path == path }
    }

    /// Adds a recording to the queue. Await the returned task to know when it is finished.
    @discardableResult
    func enqueue(_ folder: URL) -> Task<Void, Never> {
        schedule(folder, makeDoc: false)
    }

    func finish(_ folder: URL, choice: WhenReady, calendar: CalendarNames.Query? = nil) -> Task<Void, Never> {
        if let calendar, var meta = SessionMeta.load(folder) {
            CalendarNames.apply(calendar, to: &meta)
            meta.save(folder)
        }
        if choice != .notify { fresh[folder] = choice }
        return enqueue(folder)
    }

    private func schedule(_ folder: URL, makeDoc: Bool) -> Task<Void, Never> {
        let work = Work(path: folder.standardizedFileURL.path, makeDoc: makeDoc)
        if !queued.insert(work).inserted, let tail { return tail }
        let prev = tail
        let task = Task {
            await prev?.value
            if makeDoc { await self.writeDoc(folder: folder) }
            else { await self.process(folder: folder) }
            self.queued.remove(work)
        }
        tail = task
        return task
    }

    /// Folders left unfinished by a crash, a quit mid-call or a failed transcription.
    /// Called before the detection loop starts, so a live recording can never be in this list.
    nonisolated static func orphans() -> [URL] {
        let dirs = (try? FileManager.default.contentsOfDirectory(at: Paths.audio, includingPropertiesForKeys: nil)) ?? []
        return dirs.sorted { $0.lastPathComponent < $1.lastPathComponent }.filter { dir in
            guard let m = SessionMeta.load(dir) else { return false }
            return m.status == "recording" || m.status == "recorded"
                || (m.status == "failed" && (m.attempts ?? 0) < maxAttempts)
                || (m.status == "done" && m.allowsNotes && m.notes != "done" && m.notes != "off"
                    && (m.notesAttempts ?? 0) < maxAttempts)
        }
    }

    private func process(folder: URL) async {
        guard var meta = SessionMeta.load(folder) else { Log.info("no session.json in \(folder.lastPathComponent)"); return }
        if meta.status == "done" {
            if meta.notes != "done" { await writeNotes(folder: folder, meta: &meta) }
            await MainActor.run { NotificationCenter.default.post(name: .earshotTranscriptsChanged, object: nil) }
            return
        }
        if meta.ended == nil {   // recovered after a crash: latest write across both tracks
            meta.ended = Self.lastWrite(folder) ?? Date()
        }
        let duration = meta.ended!.timeIntervalSince(meta.started)
        meta.attempts = (meta.attempts ?? 0) + 1
        Log.info("transcribing \(meta.id) (\(Int(duration))s, attempt \(meta.attempts!))")
        let t0 = Date()

        let ownerName = Profile.load().name
        var me: [Segment], them: [Segment]
        var meWords: [Transcriber.Word] = [], themWords: [Transcriber.Word] = []
        do {
            (me, meWords) = try await transcribeTrack(folder, "me", speaker: ownerName)
            (them, themWords) = try await transcribeTrack(folder, "them", speaker: "Them")
            do {
                if let cleaned = try await cleanMic(folder, me: meWords, them: themWords, speaker: ownerName) { (me, meWords) = cleaned }
            } catch {
                Log.info("echo removal failed, keeping the original mic: code \((error as NSError).code)")
                try? FileManager.default.removeItem(at: folder.appendingPathComponent("me-clean.caf"))
            }
        } catch {
            // Keep the audio and retry on a later launch; never save an empty transcript for a failure.
            meta.status = "failed"
            meta.save(folder)
            Log.info("transcription failed \(meta.id) (audio kept, will retry): code \((error as NSError).code)")
            return
        }
        // Split the call track by voice into Speaker 1, 2, 3... Never fatal: on failure it stays "Them".
        var remoteVoices: [String: [Float]] = [:]
        var remoteTurns: [Diarizer.Turn] = []
        var remoteCount = 0
        if Diarizer.enabled, !themWords.isEmpty, let audio = trackURL(folder, "them") {
            let d0 = Date()
            do {
                let r = try await Diarizer.analyze(url: audio)
                let (segs, ids) = Diarizer.labelWithIDs(Diarizer.assign(words: themWords, turns: r.turns), fixes: Vocabulary.load().fixes)
                if !segs.isEmpty {
                    them = segs
                    remoteVoices = r.voices
                    remoteTurns = r.turns
                    remoteCount = ids.count
                    Log.info("speakers: \(ids.count) voices on the call track (\(r.turns.count) turns, \(Int(Date().timeIntervalSince(d0)))s)")
                }
            } catch {
                Log.info("speaker separation failed, keeping one Them track: code \((error as NSError).code)")
            }
        }
        // Split your mic too, so people in the room with you get their own Speaker labels. The mic is silenced
        // while anyone on the call talks first (their voices from your speakers), then split by voice.
        // Only with a saved voice: "the voice that talks most is you" picked the wrong person in testing, and a
        // wrong label is worse than none, so without a clear match your whole mic stays yours.
        if Diarizer.enabled, Settings.splitMic, meWords.count >= 20, let saved = Voiceprint.load()?.embedding, let audio = trackURL(folder, "me-clean") ?? trackURL(folder, "me") {
            do {
                let r = try await Diarizer.analyzeMic(url: audio, silence: remoteTurns)
                let talk = Diarizer.talkTime(r.turns)
                let mv = Diarizer.classifyMic(talk: talk, voices: r.voices, remote: remoteVoices, owner: saved)
                let scores = r.voices.map { String(format: "%@ %.2f", $0.key, Diarizer.cosine($0.value, saved)) }.sorted().joined(separator: ", ")
                if let owner = mv.owner, let m = mv.ownerMatch {
                    let words = Diarizer.assignMic(words: meWords, turns: r.turns, remoteTurns: remoteTurns, owner: owner, echo: mv.echo)
                    let (segs, _) = Diarizer.labelWithIDs(words, fixes: Vocabulary.load().fixes, names: [owner: ownerName], firstNumber: remoteCount + 1)
                    if !segs.isEmpty { me = segs }
                    Log.info(String(format: "mic: you = your saved voice (%.2f match), %d other voices in the room, %d echo [%@]", m, mv.others.count, mv.echo.count, scores))
                    if m >= Diarizer.sameVoice, let e = r.voices[owner] { Voiceprint.add(e) }
                } else {
                    Log.info("mic: saved voice not recognised, keeping your mic as one voice [\(scores)]")
                }
            } catch {
                Log.info("mic voice separation failed, keeping your mic as one voice: code \((error as NSError).code)")
            }
        }

        for i in me.indices { me[i].source = "me" }
        for i in them.indices { them[i].source = "them" }
        let merged = TranscriptBuilder.renumber(TranscriptBuilder.merge(me: me, them: them))
        let words = merged.reduce(0) { $0 + $1.text.split(separator: " ").count }

        // Only unattended starts can be false triggers. Preserve long, wordless
        // recordings in case a capture problem needs investigation.
        if meta.auto && ((words == 0 && duration < 600) || (duration < Settings.minSeconds && words < Settings.minWords)) {
            fresh[folder] = nil
            meta.status = "discarded"
            meta.save(folder)
            do {
                try trash(folder)
                Log.info("discarded automatic recording \(meta.id) (\(Int(duration))s, \(words) words)")
            } catch {
                Log.info("could not move discarded recording \(meta.id) to Trash: code \((error as NSError).code)")
            }
            return
        }

        do {
            let name = try TranscriptBuilder.write(meta: meta, segments: merged, words: words, duration: duration)
            meta.transcript = name
            meta.status = "done"
            meta.save(folder)
            Log.info("transcript ready words=\(words) took=\(Int(Date().timeIntervalSince(t0)))s")
        } catch {
            meta.status = "failed"
            meta.save(folder)
            Log.info("transcript write failed \(meta.id) (will retry): code \((error as NSError).code)")
            return
        }
        compress(folder, "me.caf", "me.m4a")
        compress(folder, "them.caf", "them.m4a")
        compress(folder, "me-clean.caf", "me-clean.m4a")
        await writeNotes(folder: folder, meta: &meta)
        if meta.notes != "done", let name = meta.transcript {
            let url = Paths.transcripts.appendingPathComponent(name)
            if let page = try? NotesPage.load(url) { try? page.save(url) }
            notify(meta, error: meta.localNotesOnly == true ? LocalNotes.problem : nil)
        }
        await MainActor.run { NotificationCenter.default.post(name: .earshotTranscriptsChanged, object: nil) }
    }

    private func notify(_ meta: SessionMeta, link: String? = nil, error: String? = nil) {
        guard Paths.scratch == nil, let name = meta.transcript else { return }
        let file = Paths.transcripts.appendingPathComponent(name)
        Notify.shared.transcriptReady(title: meta.title ?? "\(meta.app) call", file: file,
                                      hasNotes: meta.notes == "done", id: meta.id, link: link, error: error)
    }

    /// Notes for a finished transcript. Failures keep the transcript as is and retry on a later launch.
    private func writeNotes(folder: URL, meta: inout SessionMeta) async {
        guard let name = meta.transcript else { return }
        guard meta.allowsNotes else {
            fresh[folder] = nil
            if meta.notes != "done" { meta.notes = "off"; meta.save(folder) }
            return
        }
        let url = Paths.transcripts.appendingPathComponent(name)
        if let md = try? String(contentsOf: url, encoding: .utf8), md.contains(TranscriptBuilder.noSpeech) {
            fresh[folder] = nil
            meta.notes = "off"   // nothing to summarize; don't send an empty transcript to Claude
            meta.save(folder)
            return
        }
        let provider = NotesProvider.current
        if meta.localNotesOnly == true, provider != .local { return }
        if provider == .local {
            meta.localNotesOnly = true
            meta.save(folder)
        }
        meta.notesAttempts = (meta.notesAttempts ?? 0) + 1
        do {
            let destination = meta.notesDestination
            let run: Generate = generate ?? { url, roster, names in
                try await Notes.generate(transcript: url, roster: roster, previousNames: names, provider: provider, destination: destination)
            }
            let generated = try await run(url, meta.roster, meta.speakerNames)
            let page = try Notes.apply(generated, to: url, meta: meta)
            let notes = page.notes ?? generated
            meta.speakerNames = page.names
            if meta.title == nil, !notes.title.isEmpty { meta.title = notes.title }
            meta.notes = "done"
            Log.info("notes added")
            let link = (try? String(contentsOf: url, encoding: .utf8)).flatMap(NotesDoc.link(in:))
            do {
                try NotesDoc.saveNotes(notes, folder: folder)
                if meta.notesDoc == "unavailable" { meta.notesDoc = nil }
            } catch {
                // A previous notes.json could still exist after a failed Redo. Never publish that copy.
                if link == nil, meta.notesDoc == nil { meta.notesDoc = "unavailable" }
                Log.info("could not save notes for a Doc: code \((error as NSError).code)")
            }
            meta.save(folder)
            if let choice = fresh.removeValue(forKey: folder), choice == WhenReady.current {
                if choice == .claude {
                    await writeDoc(folder: folder, automatic: true)
                    return
                }
                await arrive(NotesArrival(file: url))
            }
            notify(meta, link: link)
            return
        } catch {
            meta.notes = "failed"
            Log.info("notes failed (attempt \(meta.notesAttempts!))")
        }
        meta.save(folder)
    }

    /// Manual requests share the same serialized, one-page-per-call path.
    func requestDoc(id: String) async {
        guard !id.isEmpty, !id.contains("/"), id != ".", id != ".." else { return }
        let folder = Paths.audio.appendingPathComponent(id)
        guard let meta = SessionMeta.load(folder), meta.id == id else {
            if Paths.scratch == nil { Notify.shared.notesUnavailable() }
            return
        }
        await schedule(folder, makeDoc: true).value
    }

    private func writeDoc(folder: URL, automatic: Bool = false) async {
        guard var meta = SessionMeta.load(folder), meta.status == "done", meta.notes == "done",
              let name = meta.transcript else {
            if Paths.scratch == nil { Notify.shared.notesUnavailable() }
            return
        }
        let url = Paths.transcripts.appendingPathComponent(name)
        // A general preference to make pages never authorizes a FaceTime page.
        if automatic, meta.app == "FaceTime" || meta.bundleID?.hasPrefix("com.apple.FaceTime") == true {
            await arrive(NotesArrival(file: url, reason: "FaceTime calls can be personal, so Earshot didn’t make a Claude page."))
            notify(meta)
            return
        }
        var result = NotesArrival(file: url)
        if let md = try? String(contentsOf: url, encoding: .utf8) {
            if let link = NotesDoc.link(in: md) {
                result.link = link
            } else if meta.notesDoc == nil, let n = NotesDoc.loadNotes(folder: folder) {
                // Reserve this call before crossing the process boundary. An interrupted
                // request might already have made a page. Never repeat it on recovery.
                meta.notesDoc = "pending"
                meta.notesDocAttempts = (meta.notesDocAttempts ?? 0) + 1
                meta.save(folder)
                if SessionMeta.load(folder)?.notesDoc == "pending" {
                    do {
                        let doc = NotesDoc.markdown(n, meta: meta, owner: Profile.load().name, names: meta.speakerNames ?? [:])
                        let page = try await publish(doc.title, doc.date, doc.markdown)
                        guard NotesDoc.firstLink(in: page.url) == page.url else { throw NotesError("Invalid page link") }
                        NotesDoc.stamp(page.url, transcript: url, id: meta.id)
                        result.link = page.url
                        meta.notesDoc = "done"
                    } catch {
                        meta.notesDoc = "unverified"
                        if error is NotesDoc.Mismatch {
                            result.reason = "The Claude page didn’t match your notes. Check Claude before sharing."
                        } else if error is NotesDoc.ConnectorMissing || error.localizedDescription.contains("CLI not found") {
                            result.reason = "Earshot couldn’t make a Claude page. Check that Claude Code is signed in and connected."
                            meta.notesDoc = nil
                        } else {
                            result.reason = "Claude didn’t confirm a page. Check Claude for this call."
                        }
                        Log.info("Claude page could not be verified")
                    }
                    meta.save(folder)
                } else { result.reason = "Earshot couldn’t save the page request on this Mac." }
            } else { result.reason = "A page may already exist or the notes are unavailable. Check Claude for this call." }
        } else { result.reason = "Earshot couldn’t read this call’s notes." }
        notify(meta, link: result.link, error: result.reason)
        if automatic { await arrive(result) }
        await MainActor.run { NotificationCenter.default.post(name: .earshotTranscriptsChanged, object: nil) }
    }

    /// Serialize edits with Redo, Doc requests and other Action Items writes.
    func edit(_ url: URL, revision: UUID?, change: SpeakerEdits?) async throws -> NotesPage {
        while !queued.isEmpty { await tail?.value }
        var page = try NotesPage.load(url)
        guard Paths.isLeaf(page.meta.id), page.revision == revision, var record = page.speakers else {
            throw NotesError("The notes changed. Reopen this call to see the latest version.")
        }
        if let change {
            guard change.moves.allSatisfy({ record.lines.indices.contains($0.key) && record.labels.contains($0.value) }),
                  change.names.allSatisfy({ record.labels.contains($0.key) && !$0.value.isEmpty && Notes.clean($0.value, max: 40) == $0.value })
            else { throw NotesError("Use a short, plain name for each speaker.") }
            record.history.append(record.edits)
            record.edits = change
        } else if let previous = record.history.popLast() { record.edits = previous }
        page.speakers = record
        let folder = Paths.audio.appendingPathComponent(page.meta.id)
        let current = SessionMeta.load(folder)
        let original = try String(contentsOf: url, encoding: .utf8)
        try Notes.persist(&page, to: url, original: original, applyFixes: false)
        if var meta = current {
            meta.speakerNames = page.names
            if let n = page.notes {
                do { try NotesDoc.saveNotes(n, folder: folder) }
                catch { if meta.notesDoc == nil { meta.notesDoc = "unavailable" } }
            }
            meta.save(folder)
        }
        return page
    }

    /// Menu: write the notes again for one call.
    func redoNotes(folder: URL) async {
        while busy(folder) { await tail?.value }
        guard var meta = SessionMeta.load(folder), meta.status == "done" else { return }
        fresh[folder] = nil
        guard Settings.notesEnabled else { return }
        meta.rememberNotesChoice()
        meta.notesAttempts = 0
        meta.save(folder)
        await enqueue(folder).value
    }

    /// Latest modification time of either track (the call-audio track goes quiet when nothing plays).
    private static func lastWrite(_ folder: URL) -> Date? {
        ["me.caf", "them.caf"].compactMap { name in
            (try? FileManager.default.attributesOfItem(atPath: folder.appendingPathComponent(name).path))?[.modificationDate] as? Date
        }.max()
    }

    private func trackURL(_ folder: URL, _ base: String) -> URL? {
        let caf = folder.appendingPathComponent(base + ".caf"), m4a = folder.appendingPathComponent(base + ".m4a")
        let url = FileManager.default.fileExists(atPath: caf.path) ? caf : m4a
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    /// On speakers your mic also hears the call. Removes it (call track as the reference), saves the cleaned mic
    /// as me-clean.caf beside the original and returns its transcript. nil keeps the original: no echo found,
    /// the setting is off, or the cleaned mic lost too much of your own speech.
    private func cleanMic(_ folder: URL, me: [Transcriber.Word], them: [Transcriber.Word], speaker: String) async throws -> (segments: [Segment], words: [Transcriber.Word])? {
        guard EchoCanceller.enabled, me.count >= 20, them.count >= 20,
              let micURL = trackURL(folder, "me"), let callURL = trackURL(folder, "them") else { return nil }
        let t0 = Date()
        let mic = try AudioConverter().resampleAudioFile(micURL), call = try AudioConverter().resampleAudioFile(callURL)
        guard let r = EchoCanceller.clean(mic: mic, call: call) else { return nil }
        let out = folder.appendingPathComponent("me-clean.caf")
        try Self.writeCAF(r.samples, to: out)
        let heard = try await transcribeTrack(folder, "me-clean", speaker: speaker).words
        let words = EchoCanceller.dropResidue(heard, in: r)
        Log.info(String(format: "%@, %d -> %d mic words (%d faint echo words dropped), %ds", r.summary, me.count, words.count, heard.count - words.count, Int(Date().timeIntervalSince(t0))))
        return (Transcriber.segments(words, speaker: speaker), words)
    }

    static func writeCAF(_ samples: [Float], to url: URL) throws {
        let f = try AVAudioFile(forWriting: url,
                                settings: [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 16_000.0, AVNumberOfChannelsKey: 1,
                                           AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false],
                                commonFormat: .pcmFormatFloat32, interleaved: false)
        let fmt = f.processingFormat
        var i = 0
        while i < samples.count {
            let n = min(160_000, samples.count - i)
            guard let b = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(n)) else { break }
            b.frameLength = AVAudioFrameCount(n)
            samples.withUnsafeBufferPointer { b.floatChannelData![0].update(from: $0.baseAddress! + i, count: n) }
            try f.write(from: b)
            i += n
        }
    }

    /// Throws on real failures (unreadable audio, speech model missing). A missing track is just empty.
    private func transcribeTrack(_ folder: URL, _ base: String, speaker: String) async throws -> (segments: [Segment], words: [Transcriber.Word]) {
        guard let url = trackURL(folder, base) else { return ([], []) }
        return try await transcribe(url, speaker)
    }

    /// CAF (crash-safe while recording) to AAC m4a (about 11 MB an hour) once the transcript exists.
    private func compress(_ folder: URL, _ caf: String, _ m4a: String) {
        let src = folder.appendingPathComponent(caf), dst = folder.appendingPathComponent(m4a)
        guard FileManager.default.fileExists(atPath: src.path) else { return }
        do {
            let input = try AVAudioFile(forReading: src)
            let output = try AVAudioFile(forWriting: dst,
                                         settings: [AVFormatIDKey: kAudioFormatMPEG4AAC,
                                                    AVSampleRateKey: input.processingFormat.sampleRate,
                                                    AVNumberOfChannelsKey: 1,
                                                    AVEncoderBitRateKey: 24_000],
                                         commonFormat: .pcmFormatFloat32, interleaved: false)
            guard let buf = AVAudioPCMBuffer(pcmFormat: input.processingFormat, frameCapacity: 160_000) else { return }
            while input.framePosition < input.length {
                try input.read(into: buf)
                if buf.frameLength == 0 { break }
                try output.write(from: buf)
            }
            output.close()
            let check = try AVAudioFile(forReading: dst)
            if abs(Double(check.length) - Double(input.length)) < input.processingFormat.sampleRate * 2 {
                try FileManager.default.removeItem(at: src)   // our own intermediate; the m4a replaces it
            } else {
                Log.info("compress length mismatch for \(caf), keeping CAF")
            }
        } catch {
            Log.info("compress \(caf) failed, keeping CAF: code \((error as NSError).code)")
        }
    }

    /// Hourly while the app runs (the Mac stays up for weeks): retry failed transcripts and notes, prune old audio.
    /// `live` is the folder being recorded right now, which must never be picked up.
    func maintenance(live: URL?) {
        let livePath = live?.standardizedFileURL.path
        for dir in Self.orphans() where dir.standardizedFileURL.path != livePath {
            if busy(dir) { continue }
            guard let meta = SessionMeta.load(dir) else { continue }
            // "recording" folders belong to launch recovery: a call may have started since `live` was read.
            if meta.status == "recording" { continue }
            // Back off: wait 3 h after the first failure, 6 h after the second, so a few offline hours
            // don't use up every attempt.
            let tries = meta.status == "done" ? (meta.notesAttempts ?? 0) : (meta.attempts ?? 0)
            let touched = (try? FileManager.default.attributesOfItem(atPath: dir.appendingPathComponent("session.json").path))?[.modificationDate] as? Date ?? .distantPast
            if Date().timeIntervalSince(touched) < Double(max(1, tries)) * Settings.retryBackoffSeconds { continue }
            Log.info("maintenance: retrying \(dir.lastPathComponent)")
            enqueue(dir)
        }
        pruneAudio()
    }

    /// Moves audio older than the retention window to the Trash. Transcripts are kept forever.
    func pruneAudio() {
        let days = Settings.keepAudioDays
        guard days > 0 else { return }
        let cutoff = Date().addingTimeInterval(-Double(days) * 86_400)
        let dirs = (try? FileManager.default.contentsOfDirectory(at: Paths.audio, includingPropertiesForKeys: nil)) ?? []
        for dir in dirs {
            guard let meta = SessionMeta.load(dir), meta.status == "done", meta.started < cutoff, !busy(dir) else { continue }
            try? FileManager.default.trashItem(at: dir, resultingItemURL: nil)
            Log.info("audio older than \(days) days moved to Trash: \(meta.id)")
        }
    }
}

extension Notification.Name {
    static let earshotTranscriptsChanged = Notification.Name("earshotTranscriptsChanged")
}

// MARK: - Transcript

enum TranscriptBuilder {
    static let noSpeech = "_No speech was recognized in this recording._"

    private static func words(_ s: String) -> [String] {
        s.lowercased().split { !$0.isLetter && !$0.isNumber && $0 != "'" }.map(String.init)
    }

    /// When you're on speakers, your mic hears the other side too, at the same moment and in the same words.
    /// A Me line counts as echo only if it overlaps a Them line in time AND repeats its word pairs in order.
    /// Reading feedback back afterwards ("strawberries forward, avocados back") is kept.
    static func isEcho(_ m: Segment, them: [Segment]) -> Bool {
        let mw = words(m.text)
        guard !mw.isEmpty else { return true }
        let near = them.filter { m.start < $0.end + 0.5 && m.end > $0.start - 0.5 }
        guard !near.isEmpty else { return false }
        let tw = near.flatMap { words($0.text) }
        if mw.count < 3 {
            // Short lines ("yeah", "okay"): echo only if the exact phrase appears in the overlapping Them text
            return tw.joined(separator: " ").contains(mw.joined(separator: " "))
        }
        var themPairs = Set<String>()
        for i in 0..<max(0, tw.count - 1) { themPairs.insert(tw[i] + " " + tw[i + 1]) }
        let pairs = (0..<(mw.count - 1)).map { mw[$0] + " " + mw[$0 + 1] }
        let hits = pairs.filter { themPairs.contains($0) }.count
        return Double(hits) / Double(pairs.count) >= 0.6
    }

    /// "Speaker N" labels numbered 1, 2, 3 in order of first appearance across both tracks (no gaps).
    static func renumber(_ segs: [Segment]) -> [Segment] {
        var map: [String: String] = [:]
        for s in segs where s.speaker.range(of: #"^Speaker \d+$"#, options: .regularExpression) != nil && map[s.speaker] == nil {
            map[s.speaker] = "Speaker \(map.count + 1)"
        }
        return segs.map { var s = $0; s.speaker = map[s.speaker] ?? s.speaker; return s }
    }

    static func merge(me: [Segment], them: [Segment]) -> [Segment] {
        let keptMe = me.filter { !isEcho($0, them: them) }
        let all = (keptMe + them).sorted { $0.start < $1.start }
        var out: [Segment] = []
        for s in all {
            if var last = out.last, last.speaker == s.speaker, s.start - last.end < 2.0 {
                last.text += " " + s.text
                last.end = max(last.end, s.end)
                out[out.count - 1] = last
            } else {
                out.append(s)
            }
        }
        return out
    }

    /// Writes Transcripts/<date>_<time>_<app>[_title].md and appends a line to index.jsonl.
    static func write(meta: SessionMeta, segments: [Segment], words: Int, duration: Double) throws -> String {
        Paths.ensure()
        let started = meta.started, ended = meta.ended ?? Date()
        let title = Notes.clean(meta.title ?? "\(meta.app) call", max: 180)
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.dateFormat = "yyyy-MM-dd_HHmm"
        var base = "\(df.string(from: started))_\(Fmt.slug(meta.app))"
        if let t = meta.title, !Fmt.slug(t).isEmpty { base += "_\(Fmt.slug(t))" }
        var name = base + ".md"
        var n = 2
        while FileManager.default.fileExists(atPath: Paths.transcripts.appendingPathComponent(name).path) {
            name = "\(base)-\(n).md"; n += 1
        }

        let human = DateFormatter()
        human.dateFormat = "EEE MMM d, yyyy"
        let time = DateFormatter()
        time.dateFormat = "h:mm a"
        let minutes = Int((duration / 60).rounded())

        var md = """
        ---
        title: "\(title.replacingOccurrences(of: "\"", with: "'"))"
        app: "\(meta.app)"
        started: \(Fmt.iso.string(from: started))
        ended: \(Fmt.iso.string(from: ended))
        duration_min: \(minutes)
        words: \(words)
        speakers: \(Set(segments.map(\.speaker)).count)
        auto: \(meta.auto)
        audio: "Audio/\(meta.id)"
        ---

        # \(title)

        \(meta.app) · \(human.string(from: started)) · \(time.string(from: started)) to \(time.string(from: ended)) (\(minutes) min)

        """
        md += "\n\(Notes.startMarker)\n\(meta.allowsNotes && !segments.isEmpty ? "_Notes are being written._\n" : "")\(Notes.endMarker)\n\n## Transcript\n"
        if segments.isEmpty {
            md += "\n\(noSpeech)\n"
        }
        for s in segments {
            md += "\n**\(s.speaker)** [\(Fmt.clock(s.start))]\n\(s.text)\n"
        }
        let file = Paths.transcripts.appendingPathComponent(name)
        try md.write(to: file, atomically: true, encoding: .utf8)
        let owner = Profile.load().name
        let lines = segments.map { SpeakerRecord.Line(label: $0.speaker, start: $0.start, end: $0.end,
                                                      track: $0.source ?? ($0.speaker == owner ? "me" : "them")) }
        try NotesPage(meta: meta, owner: owner, notes: nil, names: [:], model: "",
                      speakers: SpeakerRecord(lines: lines, originalOwner: owner), revision: UUID()).store(file)

        let entry: [String: Any] = [
            "id": meta.id, "title": title, "app": meta.app,
            "started": Fmt.iso.string(from: started), "ended": Fmt.iso.string(from: ended),
            "duration_min": minutes, "words": words, "file": "Transcripts/\(name)",
        ]
        if let data = try? JSONSerialization.data(withJSONObject: entry, options: [.sortedKeys]) {
            let line = data + Data("\n".utf8)
            try appendLine(line, to: Paths.index)
        }
        return name
    }

    /// Rewrites one call's title in index.jsonl (used when Claude names an untitled call).
    static func updateIndexTitle(id: String, title: String) { updateIndex(id: id, key: "title", value: title) }

    /// Sets one field on one call's line in index.jsonl.
    static func updateIndex(id: String, key: String, value: String) {
        guard let text = try? String(contentsOf: Paths.index, encoding: .utf8) else { return }
        let lines = text.split(separator: "\n", omittingEmptySubsequences: true).map { line -> String in
            guard var obj = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                  obj["id"] as? String == id else { return String(line) }
            obj[key] = value
            guard let d = try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys]),
                  let s = String(data: d, encoding: .utf8) else { return String(line) }
            return s
        }
        try? (lines.joined(separator: "\n") + "\n").write(to: Paths.index, atomically: true, encoding: .utf8)
    }

    /// Appends with throwing APIs (the legacy FileHandle.write raises an uncatchable exception on a full disk).
    static func appendLine(_ data: Data, to url: URL) throws {
        if !FileManager.default.fileExists(atPath: url.path) { try data.write(to: url); return }
        let h = try FileHandle(forWritingTo: url)
        defer { try? h.close() }
        try h.seekToEnd()
        try h.write(contentsOf: data)
    }

    /// Session IDs of the most recent transcripts, newest first.
    static func recentIDs(_ n: Int) -> [String] {
        guard let text = try? String(contentsOf: Paths.index, encoding: .utf8) else { return [] }
        return text.split(separator: "\n").suffix(n).reversed().compactMap { line in
            (try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])?["id"] as? String
        }
    }

    /// Most recent transcripts for the menu, newest first.
    static func recent(_ n: Int) -> [(id: String, title: String, file: URL, started: String, link: String?)] {
        guard let text = try? String(contentsOf: Paths.index, encoding: .utf8) else { return [] }
        return text.split(separator: "\n").suffix(n).reversed().compactMap { line in
            guard let obj = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                  let title = obj["title"] as? String, let file = obj["file"] as? String,
                  file.hasPrefix("Transcripts/"), Paths.isTranscript(String(file.dropFirst("Transcripts/".count))),
                  Paths.isLeaf(obj["id"] as? String ?? "") else { return nil }
            return (obj["id"] as? String ?? "", title, Paths.root.appendingPathComponent(file),
                    obj["started"] as? String ?? "", (obj["notes_doc"] as? String).flatMap { NotesDoc.firstLink(in: $0) == $0 ? $0 : nil })
        }
    }
}
