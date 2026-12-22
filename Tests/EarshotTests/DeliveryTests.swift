import Foundation
import Testing
@testable import Earshot

extension ScratchCalls {
    @Test @MainActor func pageOnce() async throws {
        let suite = "Delivery." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        let old = (Settings.d, Paths.scratch)
        Settings.d = defaults
        Paths.scratch = root
        defer {
            Log.flush()
            (Settings.d, Paths.scratch) = old
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        defaults.set(true, forKey: "notesDoc")
        Settings.registerDefaults()
        #expect(WhenReady.current == .notify)
        Profile.save(name: "Alex Reed", about: "Private biography")
        var sent: [String] = [], arrivals = NotesArrival.Queue()
        let link = "https://claude.ai/artifact/fictional"
        let pipeline = Pipeline(transcribe: { _, speaker in
            ([Segment(start: 1, end: 2, text: "Transcript only", speaker: speaker)], [])
        }, generate: { _, _, _ in
            var notes = try #require(samplePage().notes)
            notes.for_you.todos[0].task = "Private reminder"
            return notes
        }, publish: { _, _, markdown in
            sent.append(markdown)
            if sent.count > 1 { throw NotesError("timeout") }
            return NotesDoc.Published(url: link)
        }, arrive: { arrivals.add($0) })
        func recording(_ id: String) throws -> URL {
            let folder = Paths.audio.appendingPathComponent(id)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data().write(to: folder.appendingPathComponent("me.m4a"))
            SessionMeta(id: id, app: "Zoom", auto: false, started: Date(), ended: Date(), status: "recorded").save(folder)
            return folder
        }
        defaults.set("claude", forKey: "whenNotesReady")
        await pipeline.enqueue(try recording("recovered")).value
        await pipeline.finish(try recording("before-opt-in"), choice: .notify).value
        #expect(sent.isEmpty && !arrivals.waiting)
        let call = try recording("new")
        await pipeline.finish(call, choice: .claude).value
        await pipeline.redoNotes(folder: call)
        await pipeline.requestDoc(id: "new")
        #expect(sent.count == 1 && arrivals.items.count == 1)
        let page = try #require(sent.first)
        #expect(!page.contains("Private") && !page.contains("Transcript only"))
        #expect(page.contains("**Friday**") && page.contains("Maya Chen"))
        #expect(try #require(page.range(of: "Next steps")).lowerBound < #require(page.range(of: "Summary")).lowerBound)
        var opened = [String](), reasons = [String]()
        func tick(_ busy: Bool, _ time: Date = Date()) {
            arrivals.deliver(busy: busy, checked: time, choice: WhenReady.current,
                             browse: { opened.append($0.absoluteString); return true },
                             local: { _, why in reasons.append(why) })
        }
        tick(false, .distantPast)
        tick(true)
        #expect(opened.isEmpty)
        tick(false)
        tick(false)
        #expect(opened == [link])
        let missing = try recording("missing")
        await pipeline.finish(missing, choice: .claude).value
        await pipeline.requestDoc(id: "missing")
        await pipeline.redoNotes(folder: missing)
        tick(false)
        #expect(sent.count == 2 && opened.count == 1)
        #expect(reasons.first?.contains("confirm") == true)
        #expect(NotesDoc.link(in: "---\nnotes_doc: https://other.invalid/p\n---\n") == nil)
        defaults.set("local", forKey: "whenNotesReady")
        await pipeline.finish(try recording("local"), choice: .local).value
        tick(false)
        #expect(reasons.count == 2 && reasons.last == "" && sent.count == 2)
    }
}

extension ScratchCalls {
    @Test @MainActor func faceTimePagesRequireAnExplicitRequest() async throws {
        let suite = "FaceTimeDelivery." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        let old = (Settings.d, Paths.scratch)
        Settings.d = defaults
        Paths.scratch = root
        defer {
            Log.flush()
            (Settings.d, Paths.scratch) = old
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        Settings.registerDefaults()
        defaults.set("claude", forKey: "whenNotesReady")
        Profile.save(name: "Alex Reed", about: "")
        var pages = [String](), arrivals = NotesArrival.Queue()
        let pipeline = Pipeline(transcribe: { _, speaker in
            ([Segment(start: 0, end: 1, text: "Test conversation", speaker: speaker)], [])
        }, generate: { _, _, _ in try #require(samplePage().notes) }, publish: { title, _, _ in
            pages.append(title)
            return NotesDoc.Published(url: "https://claude.ai/artifact/fixture-\(pages.count)")
        }, arrive: { arrivals.add($0) })

        func finish(_ id: String, app: String) async throws -> URL {
            let folder = Paths.audio.appendingPathComponent(id)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data().write(to: folder.appendingPathComponent("me.m4a"))
            SessionMeta(id: id, app: app, title: id, auto: false, started: Date(), ended: Date(), status: "recorded").save(folder)
            await pipeline.finish(folder, choice: WhenReady.current).value
            return folder
        }

        let call = try await finish("personal", app: "FaceTime")
        #expect(pages.isEmpty)
        let meta = try #require(SessionMeta.load(call))
        #expect(meta.notesDoc == nil && meta.notesDocAttempts == nil)
        let file = try #require(meta.transcript)
        var local = [String](), browser = [URL]()
        func deliver() {
            arrivals.deliver(busy: false, checked: Date(), choice: WhenReady.current,
                             browse: { browser.append($0); return true },
                             local: { url, reason in
                                 local.append(url.lastPathComponent)
                                 #expect(reason.contains("FaceTime"))
                             })
        }
        deliver()
        #expect(local == [file] && browser.isEmpty)
        defaults.set(true, forKey: "notesDocFaceTime")
        _ = try await finish("legacy", app: "FaceTime")
        deliver()
        #expect(pages.isEmpty && local.count == 2 && browser.isEmpty)
        _ = try await finish("team", app: "Zoom")
        deliver()
        #expect(pages == ["team"] && browser.count == 1)
        await pipeline.requestDoc(id: "personal")
        await pipeline.requestDoc(id: "personal")
        #expect(pages == ["team", "personal"])
        #expect(SessionMeta.load(call)?.notesDoc == "done")
        #expect(!arrivals.waiting)
    }
}
