import Foundation
import Testing
@testable import Earshot

extension ScratchCalls {
    @Test func automaticRecordingFilter() async throws {
        let suite = "EarshotTests." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(suite)
        let trash = root.appendingPathComponent("Fixture Trash")
        let old = (Settings.d, Paths.scratch)
        Settings.d = defaults
        Paths.scratch = root
        defer {
            Log.flush()
            (Settings.d, Paths.scratch) = old
            defaults.removePersistentDomain(forName: suite)
            try? fm.removeItem(at: root)
        }
        Settings.registerDefaults()
        Profile.save(name: "Alex", about: "Test")
        try fm.createDirectory(at: trash, withIntermediateDirectories: true)

        let cases: [(id: String, auto: Bool, seconds: Double, words: Int, discard: Bool)] = [
            ("automatic", true, 45, 2, true),
            ("silent", true, 599, 0, true),
            ("below", true, 59, 14, true),
            ("agreed", false, 45, 2, false),
            ("manual", false, 45, 2, false),
            ("agreedSilent", false, 45, 0, false),
            ("minute", true, 60, 1, false),
            ("fifteen", true, 45, 15, false),
            ("long", true, 600, 0, false)
        ]
        for item in cases {
            let folder = Paths.audio.appendingPathComponent(item.id)
            let moved = trash.appendingPathComponent(item.id)
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data().write(to: folder.appendingPathComponent("me.m4a"))
            let now = Date()
            SessionMeta(id: item.id, app: item.id == "manual" ? "Manual" : "Zoom", auto: item.auto,
                        started: now, ended: now.addingTimeInterval(item.seconds), status: "recorded").save(folder)
            var notesRuns = 0
            let pipeline = Pipeline(transcribe: { _, speaker in
                guard item.words > 0 else { return ([], []) }
                let text = Array(repeating: "test", count: item.words).joined(separator: " ")
                return ([Segment(start: 0, end: 1, text: text, speaker: speaker)], [])
            }, generate: { _, _, _ in
                notesRuns += 1
                return try #require(samplePage().notes)
            }, trash: { try fm.moveItem(at: $0, to: moved) })
            await pipeline.enqueue(folder).value
            let meta = try #require(SessionMeta.load(item.discard ? moved : folder))
            #expect(meta.status == (item.discard ? "discarded" : "done"))
            #expect(fm.fileExists(atPath: moved.path) == item.discard)
            #expect(notesRuns == (item.discard || item.words == 0 ? 0 : 1))
            if item.discard {
                #expect(meta.transcript == nil && meta.notes == nil)
                #expect(!fm.fileExists(atPath: Paths.index.path))
                #expect((try? fm.contentsOfDirectory(atPath: Paths.transcripts.path))?.isEmpty ?? true)
            } else {
                let name = try #require(meta.transcript)
                #expect(fm.fileExists(atPath: Paths.transcripts.appendingPathComponent(name).path))
            }
        }
        #expect(Pipeline.orphans().isEmpty)
    }
}
