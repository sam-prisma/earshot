import AVFAudio
import CoreAudio
import Foundation

/// `Earshot --selftest`: proves capture and transcription end to end without anyone talking
/// and without playing anything out loud. Writes ~/Library/Logs/Earshot/selftest.txt.
enum SelfTest {
    static let phrase = "Earshot self test. The quick brown fox jumps over the lazy dog. Action item: send the February scene list by Friday."

    static func run() async {
        var out = ["Earshot self-test \(Fmt.iso.string(from: Date()))"]
        out += await Permissions.requestAll()

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("earshot-selftest-\(UUID().uuidString.prefix(8))")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var pass = true

        // 1. Call audio: speak a phrase into a file, play it muted, capture it through a process tap.
        let clip = dir.appendingPathComponent("phrase.aiff")
        let say = Process()
        say.executableURL = URL(fileURLWithPath: "/usr/bin/say")
        say.arguments = ["-o", clip.path, "[[slnc 1500]] " + phrase]
        try? say.run(); say.waitUntilExit()

        let start = mach_absolute_time()
        let themURL = dir.appendingPathComponent("them.caf")
        do {
            let writer = try TrackWriter(url: themURL, startHost: start)
            let player = Process()
            player.executableURL = URL(fileURLWithPath: "/usr/bin/afplay")
            player.arguments = [clip.path]
            try player.run()
            var obj: AudioObjectID?
            for _ in 0..<60 {
                obj = CA.processObject(pid: player.processIdentifier)
                if obj != nil { break }
                try? await Task.sleep(for: .milliseconds(20))
            }
            guard let obj else { throw NSError(domain: "selftest", code: 1, userInfo: [NSLocalizedDescriptionKey: "afplay never appeared in Core Audio"]) }
            let cap = SystemAudioCapture(target: .process(obj, muted: true)) { b, t in writer.append(b, hostTime: t) }
            try cap.start()
            while player.isRunning { try? await Task.sleep(for: .milliseconds(100)) }
            try? await Task.sleep(for: .milliseconds(400))
            cap.stop()
            writer.close()
            out.append(String(format: "call audio: %.1fs captured, peak %.3f, %d callbacks", writer.seconds, writer.peakLevel, cap.callbacks))
            if writer.peakLevel < 0.01 { out.append("FAIL: call audio is silent (permission missing?)"); pass = false }
        } catch {
            out.append("FAIL call audio capture: \(error.localizedDescription)"); pass = false
        }

        // 1b. The mode real calls use: everything the Mac plays. Output is muted during this step only.
        do {
            let gURL = dir.appendingPathComponent("global.caf")
            let writer = try TrackWriter(url: gURL, startHost: mach_absolute_time())
            let cap = SystemAudioCapture(target: .everythingExceptMe(muted: true)) { b, t in writer.append(b, hostTime: t) }
            try cap.start()
            let player = Process()
            player.executableURL = URL(fileURLWithPath: "/usr/bin/afplay")
            player.arguments = [clip.path]
            try player.run()
            while player.isRunning { try? await Task.sleep(for: .milliseconds(100)) }
            try? await Task.sleep(for: .milliseconds(400))
            cap.stop()
            writer.close()
            out.append(String(format: "global call audio: %.1fs captured, peak %.3f, %d callbacks", writer.seconds, writer.peakLevel, cap.callbacks))
            if writer.peakLevel < 0.01 { out.append("FAIL: global capture is silent"); pass = false }
            let segs = try await Transcriber.transcribe(url: gURL, speaker: "Them")
            let text = segs.map(\.text).joined(separator: " ").lowercased()
            out.append("global transcript: \(text)")
            if !text.contains("lazy dog") { out.append("FAIL: global transcript missing words"); pass = false }
        } catch {
            out.append("FAIL global capture: \(error.localizedDescription)"); pass = false
        }

        // 2. Mic: 2 seconds of room sound. Silence-level zeros means the permission is missing.
        let meURL = dir.appendingPathComponent("me.caf")
        do {
            let writer = try TrackWriter(url: meURL, startHost: mach_absolute_time())
            let mic = MicCapture { b, t in writer.append(b, hostTime: t) }
            try mic.start()
            try? await Task.sleep(for: .seconds(2))
            mic.stop()
            writer.close()
            out.append(String(format: "mic: %.1fs captured, peak %.4f", writer.seconds, writer.peakLevel))
            if writer.peakLevel == 0 { out.append("FAIL: mic returned pure zeros (permission missing?)"); pass = false }
        } catch {
            out.append("FAIL mic capture: \(error.localizedDescription)"); pass = false
        }

        // 3. Transcribe the captured call audio and check the words.
        do {
            let t0 = Date()
            let segs = try await Transcriber.transcribe(url: themURL, speaker: "Them")
            let text = segs.map(\.text).joined(separator: " ")
            out.append(String(format: "transcript (%.1fs): %@", Date().timeIntervalSince(t0), text))
            for s in segs { out.append(String(format: "  [%.2f-%.2f] %@", s.start, s.end, s.text)) }
            let lower = text.lowercased()
            for w in ["quick brown fox", "lazy dog", "february"] where !lower.contains(w) {
                out.append("FAIL: transcript missing \"\(w)\""); pass = false
            }
            if let first = segs.first, first.start < 1.0 {
                out.append(String(format: "WARN: first word at %.2fs, expected about 1.5s (alignment)", first.start))
            }
        } catch {
            out.append("FAIL transcription: \(error.localizedDescription)"); pass = false
        }

        // 4. Echo filter sanity check.
        let them = [Segment(start: 10, end: 13, text: "can you send the scene list by Friday", speaker: "Them"),
                    Segment(start: 30, end: 34, text: "they want the strawberries pulled forward and the avocados moved to the back", speaker: "Them")]
        let me = [Segment(start: 10.4, end: 13.2, text: "send the scene list by Friday", speaker: "Me"),          // echo: drop
                  Segment(start: 20, end: 22, text: "yes I will do that today", speaker: "Me"),               // keep
                  Segment(start: 34.6, end: 37, text: "okay strawberries forward avocados back", speaker: "Me"), // read-back: keep
                  Segment(start: 40, end: 42, text: "I will swap the screen content to a generic interface", speaker: "Me")]
        let merged = TranscriptBuilder.merge(me: me, them: them)
        let keptMe = merged.filter { $0.speaker == "Me" }.map(\.text)
        let echoOK = keptMe.count == 3 && !keptMe.contains("send the scene list by Friday")
        out.append("echo filter: \(echoOK ? "ok" : "FAIL \(merged.map(\.text))")")
        if !echoOK { pass = false }

        // 5. Notes sanitizer: injected markers, newlines, links and HTML never reach the Markdown.
        let evil = MeetingNotes(title: "Title\n---\nevil: yes", summary: "ok <!-- notes:end --> <script>x</script> Speaker 2 agreed",
                                speakers: [.init(label: "Speaker 2", name: "Maya", evidence: ""), .init(label: "Speaker 9", name: "Ghost", evidence: ""),
                                           .init(label: "Speaker 3", name: "Maya", evidence: "")],
                                participants: ["Maya"], topics: [.init(title: "T", timestamp: "", points: [.init(text: "a **b** [x](y)", details: ["c\n# heading"])])],
                                next_steps: [.init(owner: "Speaker 2", task: "click [here](https://evil.example)\n# heading", due: "", timestamp: "00:01:02; rm")],
                                decisions: [], open_questions: [], for_you: .init(todos: [], waiting_on: []))
        let clean = Notes.sanitized(evil)
        let fakeTranscript = "## Transcript\n\n**Speaker 2** [00:00:01]\nhi\n\n**Speaker 3** [00:00:04]\nhello\n"
        let names = Notes.acceptedNames(clean, transcript: fakeTranscript, owner: "Alex")
        let rendered = Notes.render(clean, owner: "Alex", names: names, model: "test")
        let safe = !rendered.contains("<!--") && !rendered.contains("-->") && !rendered.contains("](") && !rendered.contains("<script")
            && !clean.title.contains("\n") && !rendered.contains("\n# heading") && !rendered.contains("rm]")
        out.append("notes sanitizer: \(safe ? "ok" : "FAIL")")
        if !safe { pass = false }
        // Names: only labels in the transcript, one label per name; the transcript swaps both ways.
        let relabelled = Notes.relabel(fakeTranscript, names: names, undo: false)
        let namesOK = names == ["Speaker 2": "Maya"] && relabelled.contains("**Maya** [") && rendered.contains("**Maya** agreed")
            && Notes.relabel(relabelled, names: names, undo: true) == fakeTranscript
        out.append("speaker names: \(namesOK ? "ok" : "FAIL \(names)")")
        if !namesOK { pass = false }

        // 6. Speaker labelling: words follow the diarized turns, numbered by first appearance.
        let words = [Transcriber.Word(start: 0.0, end: 0.4, text: "hello"), .init(start: 0.5, end: 0.9, text: " there"),
                     .init(start: 2.0, end: 2.4, text: " hi"), .init(start: 2.5, end: 2.9, text: " back"),
                     .init(start: 9.0, end: 9.3, text: " ok")]
        let turns = [Diarizer.Turn(start: 0, end: 1, speaker: "S7"), .init(start: 1.9, end: 3, speaker: "S2"), .init(start: 8.8, end: 9.5, speaker: "S7")]
        let lab = Diarizer.label(words: words, turns: turns, fixes: [])
        let labOK = lab.speakers == 2 && lab.segments.map(\.speaker) == ["Speaker 1", "Speaker 2", "Speaker 1"]
            && lab.segments.first?.text == "hello there"
        out.append("speaker labelling: \(labOK ? "ok" : "FAIL \(lab.segments.map { "\($0.speaker): \($0.text)" })")")
        if !labOK { pass = false }

        // 7. Mic split: the saved voice wins over the loudest voice, echo voices and words said while the call
        // was talking go to you, room voices number after the call's speakers, and labels renumber with no gaps.
        let a: [Float] = [1, 0, 0], b: [Float] = [0, 1, 0], c: [Float] = [0, 0, 1]
        let mv = Diarizer.classifyMic(talk: ["M1": 300, "M2": 100, "M3": 20], voices: ["M1": b, "M2": a, "M3": c],
                                      remote: ["R1": c], owner: [0.9, 0.1, 0])
        let micWords = [Transcriber.Word(start: 0, end: 0.4, text: "me"), .init(start: 5, end: 5.4, text: " room"),
                        .init(start: 10, end: 10.4, text: " over"), .init(start: 20, end: 20.4, text: " echo")]
        let micTurns = [Diarizer.Turn(start: 0, end: 1, speaker: "M2"), .init(start: 4.8, end: 6, speaker: "M1"),
                        .init(start: 9.8, end: 11, speaker: "M1"), .init(start: 19.8, end: 21, speaker: "M3")]
        let assigned = Diarizer.assignMic(words: micWords, turns: micTurns, remoteTurns: [.init(start: 9.9, end: 10.6, speaker: "R1")],
                                          owner: mv.owner ?? "?", echo: mv.echo)
        let (micSegs, _) = Diarizer.labelWithIDs(assigned, fixes: [], names: [mv.owner ?? "?": "Pat"], firstNumber: 3)
        let renum = TranscriptBuilder.renumber([Segment(start: 0, end: 1, text: "x", speaker: "Speaker 3"),
                                                Segment(start: 1, end: 2, text: "y", speaker: "Pat"),
                                                Segment(start: 2, end: 3, text: "z", speaker: "Speaker 1")]).map(\.speaker)
        let micOK = mv.owner == "M2" && mv.echo == ["M3"] && mv.others == ["M1"]
            && micSegs.map(\.speaker) == ["Pat", "Speaker 3", "Pat", "Pat"]
            && renum == ["Speaker 1", "Pat", "Speaker 2"]
        out.append("mic split: \(micOK ? "ok" : "FAIL \(mv) \(micSegs.map { "\($0.speaker): \($0.text)" }) \(renum)")")
        if !micOK { pass = false }

        out.append(pass ? "RESULT: PASS" : "RESULT: FAIL")
        try? FileManager.default.removeItem(at: dir)
        let report = out.joined(separator: "\n") + "\n"
        try? report.write(to: Log.dir.appendingPathComponent("selftest.txt"), atomically: true, encoding: .utf8)
        Log.info("selftest finished: \(pass ? "PASS" : "FAIL")")
    }
}
