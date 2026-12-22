import Foundation
import Testing
@testable import Earshot

@Suite(.serialized) struct ScratchCalls {}

extension ScratchCalls {
@Test func docsOnlyOnRequest() async throws {
    let suite = "EarshotTests." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
    let old = Settings.d
    Settings.d = defaults
    Paths.scratch = root
    defer {
        Log.flush()
        Settings.d = old
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: root)
    }
    defaults.set(true, forKey: "notesDoc")
    defaults.set(true, forKey: "notesDocFaceTime")
    defaults.set(0, forKey: "retryBackoffSeconds")
    defaults.set(0, forKey: "keepAudioDays")
    Settings.registerDefaults()
    #expect(Settings.reminders)
    #expect(defaults.bool(forKey: "notesDoc"))
    Profile.save(name: "Alex", about: "Private profile")
    let id = "fictional-call"
    let folder = Paths.audio.appendingPathComponent(id)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try Data().write(to: folder.appendingPathComponent("me.m4a"))
    SessionMeta(id: id, app: "Zoom", auto: false, started: Date(), ended: Date(), status: "recorded").save(folder)

    var generated = 0
    var published = [String]()
    let link = "https://claude.ai/artifact/fictional"
    let pipeline = Pipeline(transcribe: { _, speaker in
        ([Segment(start: 0, end: 1, text: "Transcript sentinel", speaker: speaker)], [])
    }, generate: { _, _, _ in
        generated += 1
        if generated == 5 { try await Task.sleep(for: .milliseconds(100)) }
        return MeetingNotes(title: "Picnic", summary: "Lunch at noon", speakers: [], participants: [],
                            topics: [], next_steps: [], decisions: [], open_questions: [],
                            for_you: .init(todos: [.init(task: "Private task", due: "", timestamp: "")], waiting_on: []))
    }, publish: { _, _, markdown in
        published.append(markdown)
        return NotesDoc.Published(url: link)
    })
    await pipeline.enqueue(folder).value
    var meta = try #require(SessionMeta.load(folder))
    #expect(meta.notes == "done")
    #expect(generated == 1)
    #expect(published.isEmpty)
    // An old automatic Doc failed. Neither recovery nor a direct retry should even try publishing.
    meta.notesDoc = "failed"
    meta.notesDocAttempts = 1
    meta.save(folder)
    #expect(Pipeline.orphans().isEmpty)
    await pipeline.maintenance(live: nil)
    await pipeline.enqueue(folder).value
    #expect(published.isEmpty)

    meta.notes = "failed"
    meta.save(folder)
    let orphans = Pipeline.orphans()
    #expect(orphans.count == 1)
    for dir in orphans { await pipeline.enqueue(dir).value }
    #expect(generated == 2)
    meta.save(folder)
    await pipeline.maintenance(live: nil)
    await pipeline.enqueue(folder).value
    #expect(generated == 3)
    await pipeline.redoNotes(folder: folder)
    #expect(generated == 4)
    #expect(published.isEmpty)
    print("PASS legacy notesDoc=true: new call, old failure, retry, recovery, maintenance, Redo Notes produced 0 Docs")

    // An older failure may already have made a page. Do not repeat it even on click.
    await pipeline.requestDoc(id: id)
    #expect(published.isEmpty)
    meta.notesDoc = nil
    meta.notesDocAttempts = nil
    // A notification can be clicked while this same call is back in the queue for notes.
    meta.save(folder)
    let rewrite = await pipeline.enqueue(folder)
    async let click: Void = pipeline.requestDoc(id: id)
    async let duplicate: Void = pipeline.requestDoc(id: id)
    _ = await (click, duplicate)
    await rewrite.value
    #expect(published.count == 1)
    print("PASS Doc click queued behind a notes rewrite")
    await pipeline.requestDoc(id: id)
    await pipeline.redoNotes(folder: folder)
    #expect(published.count == 1)
    let sent = try #require(published.first)
    #expect(sent.contains("Lunch at noon"))
    #expect(!sent.contains("Transcript sentinel"))
    #expect(!sent.contains("Private"))
    let file = try #require(TranscriptBuilder.recent(1).first)
    #expect(file.link == link)
    let text = try String(contentsOf: file.file, encoding: .utf8)
    #expect(NotesDoc.link(in: text) == link)
    #expect(text.contains("**Claude page:** " + link))
    let oldLabel = text.replacingOccurrences(of: "**Claude page:**", with: "**Shareable notes:**")
    let restamped = NotesDoc.withLinkLine(oldLabel, link)
    #expect(!restamped.contains("**Shareable notes:**"))
    #expect(restamped.components(separatedBy: "**Claude page:**").count == 2)
    #expect(text.contains("Transcript sentinel"))
    let page = try NotesPage.load(file.file)
    let separate = try String(contentsOf: Paths.notes.appendingPathComponent(page.filename), encoding: .utf8)
    #expect(separate.contains("Lunch at noon"))
    #expect(!separate.contains("Transcript sentinel"))
    #expect(text.contains(Notes.startMarker))
    #expect(text.contains("Lunch at noon"))
    #expect(try FileManager.default.contentsOfDirectory(atPath: Paths.notes.path).count == 1)
    let retryURL = Paths.transcripts.appendingPathComponent("retry.md")
    var retry = page
    retry.meta.id = "retry-call"
    retry.meta.title = nil
    retry.notes = nil
    try retry.save(retryURL)
    let placeholder = Paths.notes.appendingPathComponent(retry.filename)
    retry.notes = page.notes
    try retry.save(retryURL)
    #expect(!FileManager.default.fileExists(atPath: placeholder.path))
    #expect(try FileManager.default.contentsOfDirectory(atPath: Paths.notes.path).count == 2)
    print("PASS explicit request: 1 stub Doc, notes only, duplicate clicks ignored, link preserved after Redo")
}
}
