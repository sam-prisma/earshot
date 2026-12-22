import Foundation
import PDFKit
import Testing
@testable import Earshot

func samplePage() -> NotesPage {
    let start = Date(timeIntervalSince1970: 1800639000)
    let meta = SessionMeta(id: "fictional-1234", app: "Zoom", title: "Spring field guide", auto: false,
                           started: start, ended: start.addingTimeInterval(1640), status: "done",
                           roster: ["Alex Reed": 3, "Maya Chen": 4, "Theo Park": 6])
    let notes = MeetingNotes(title: "Spring field guide",
        summary: "The first edition will cover six neighborhood walks. The team will test the foldout map on Saturday before sending the guide to print.",
        speakers: [.init(label: "Speaker 1", name: "Maya Chen", evidence: ""), .init(label: "Speaker 2", name: "Theo Park", evidence: "")],
        participants: ["Alex Reed", "Maya Chen", "Theo Park"],
        topics: [.init(title: "The first six walks", timestamp: "", points: [
            .init(text: "Each walk starts near a bus stop and takes less than an hour.", details: ["The river loop needs a second timing check."])])],
        next_steps: [.init(owner: "Speaker 1", task: "Confirm the print date.", due: "Friday", timestamp: "00:00:05"),
                     .init(owner: "Alex Reed", task: "Send the revised map to the group.", due: "Thursday", timestamp: "00:00:01"),
                     .init(owner: "Speaker 2", task: "Check the river crossing.", due: "", timestamp: "00:00:11")],
        decisions: [.init(item: "Use one foldout map for all six routes.", timestamp: "")],
        open_questions: [.init(item: "Can the library host a pickup point?", timestamp: "")],
        for_you: .init(todos: [.init(task: "Send the revised map to the group.", due: "Thursday", timestamp: "00:00:01")],
                       waiting_on: [.init(who: "Maya Chen", item: "Print date", due: "", timestamp: "00:00:05")]))
    return NotesPage(meta: meta, owner: "Alex Reed", notes: notes,
                     names: ["Speaker 1": "Maya Chen", "Speaker 2": "Theo Park"], model: "Fixture")
}

@Test func notesExports() throws {
    var page = samplePage()
    #expect(page.filename.contains("spring-field-guide"))
    #expect(page.markdown.contains("- [ ] Send the revised map"))
    #expect(page.markdown.contains("Maya Chen  ·  Confirm"))
    #expect(page.html.contains("<strong>Your next steps</strong>"))
    #expect(page.html.contains("<ul><li>"))
    #expect(!page.html.contains("Transcript"))
    let rich = page.richText
    #expect(rich.rtf(from: NSRange(location: 0, length: rich.length)) != nil)
    let pdf = try #require(PDFDocument(data: page.pdf()))
    #expect(pdf.pageCount == 1)
    #expect(pdf.string?.contains("Spring field guide") == true)
    page.notes?.summary = "<img src='https://example.invalid'>"
    #expect(!page.html.contains("<img"))
    page.notes?.decisions = (1...350).map { .init(item: "Decision number \($0)", timestamp: "") }
    let long = try #require(PDFDocument(data: page.pdf()))
    #expect(long.pageCount > 5)
    #expect(long.string?.contains("Decision number 350") == true)
}

extension ScratchCalls {
@Test func speakerHistory() async throws {
    let page = samplePage()
    var meta = page.meta
    let suite = "EditTests." + UUID().uuidString
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
    let old = (Paths.scratch, Settings.d)
    Paths.scratch = root
    Settings.d = try #require(UserDefaults(suiteName: suite))
    defer {
        Log.flush()
        Settings.d.removePersistentDomain(forName: suite)
        (Paths.scratch, Settings.d) = old
        try? FileManager.default.removeItem(at: root)
    }
    Settings.registerDefaults()
    Profile.save(name: "Alex Reed", about: "")
    let folder = Paths.audio.appendingPathComponent(meta.id)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try Data().write(to: folder.appendingPathComponent("me.caf"))
    let file = try TranscriptBuilder.write(meta: meta, segments: [
        .init(start: 1, end: 4, text: "Send the map.", speaker: "Alex Reed", source: "me"),
        .init(start: 5, end: 10, text: "The same words.", speaker: "Speaker 1", source: "them"),
        .init(start: 11, end: 19, text: "The same words.", speaker: "Speaker 2", source: "me"),
    ], words: 9, duration: 21)
    meta.transcript = file
    meta.save(folder)
    let url = Paths.transcripts.appendingPathComponent(file)
    var notes = try #require(page.notes)
    notes.summary = "Maya Chen will ask Theo Park."
    let ready = try Notes.apply(notes, to: url, meta: meta)
    #expect(ready.speakers?.clip(for: "Speaker 2", folder: folder)?.start == 11)
    #expect(ready.speakers?.clip(for: "Speaker 1", folder: folder) == nil)
    let pipeline = Pipeline(generate: { _, _, _ in
        var redo = notes
        redo.speakers[0].name = "Other Person"
        return redo
    })
    let merge = SpeakerEdits(names: ["Speaker 1": "Lee", "Speaker 2": "Lee"])
    let merged = try await pipeline.edit(url, revision: ready.revision, change: merge)
    let text = try String(contentsOf: url, encoding: .utf8)
    #expect(text.contains("speakers: 2"))
    #expect(text.components(separatedBy: "**Lee** [").count == 3)
    #expect(merged.notes?.participants == ["Alex Reed", "Lee"])
    #expect(merged.markdown.contains("Lee will ask Lee."))
    #expect(try String(contentsOf: ActionItems.url, encoding: .utf8).contains("Lee: Print date"))
    #expect(NotesDoc.loadNotes(folder: folder)?.next_steps.first?.owner == "Lee")
    var move = merge
    move.moves[1] = "Alex Reed"
    let moved = try await pipeline.edit(url, revision: merged.revision, change: move)
    #expect(moved.markdown.contains("- [ ] Confirm the print date."))
    #expect(try String(contentsOf: ActionItems.url, encoding: .utf8).contains("Confirm the print date."))
    #expect(try String(contentsOf: url, encoding: .utf8).contains("**Alex Reed** [00:00:05]"))
    await pipeline.redoNotes(folder: folder)
    let redone = try NotesPage.load(url)
    #expect(redone.speakers?.edits == move)
    #expect(redone.names["Speaker 1"] == "Lee")
    #expect(redone.markdown.contains("- [ ] Confirm the print date."))
    #expect(try String(contentsOf: Paths.notes.appendingPathComponent(redone.filename), encoding: .utf8) == redone.markdown)
    let first = try await pipeline.edit(url, revision: redone.revision, change: nil)
    #expect(first.speakers?.edits == merge)
    let second = try await pipeline.edit(url, revision: first.revision, change: nil)
    #expect(second.names["Speaker 1"] == "Other Person")
    #expect(second.names["Speaker 2"] == "Theo Park")
    #expect(try String(contentsOf: url, encoding: .utf8).contains("**Theo Park** [00:00:11]"))
    #expect(try String(contentsOf: url, encoding: .utf8).contains("**Other Person** [00:00:05]"))
    await #expect(throws: NotesError.self) { try await pipeline.edit(url, revision: first.revision, change: merge) }
}
}
