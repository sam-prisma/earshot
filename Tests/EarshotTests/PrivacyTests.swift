import Foundation
import Testing
@testable import Earshot

extension ScratchCalls {
    @Test func notesAreLocalUntilChosen() throws {
        let suite = "Privacy." + UUID().uuidString
        let previous = Settings.d
        Settings.d = try #require(UserDefaults(suiteName: suite))
        defer { Settings.d.removePersistentDomain(forName: suite); Settings.d = previous }
        Settings.registerDefaults()
        #expect(NotesProvider.current == .local)
        #expect(Profile.defaultName == "Me")
        var call = SessionMeta(id: "fixture", app: "Manual", auto: false, started: Date(), status: "done")
        call.rememberNotesChoice()
        #expect(call.allowsNotes)
        Settings.d.set("claude", forKey: "notesProvider")
        #expect(!call.allowsNotes)
        Settings.notesEnabled = false
        call.rememberNotesChoice()
        Settings.notesEnabled = true
        #expect(!call.allowsNotes)
        call.rememberNotesChoice()
        #expect(call.allowsNotes)
        Settings.d.set("api", forKey: "notesProvider")
        #expect(!call.allowsNotes)
        APIConfig.baseURL = "https://first.invalid/v1"
        call.rememberNotesChoice()
        #expect(call.allowsNotes)
        #expect(call.notesDestination?.contains("first") == false)
        APIConfig.baseURL = "https://second.invalid/v1"
        #expect(!call.allowsNotes)
    }

    @Test func privateFilesAndDiagnostics() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let old = Paths.scratch
        Paths.scratch = root
        defer { Log.flush(); Paths.scratch = old; try? FileManager.default.removeItem(at: root) }
        Paths.ensure()
        for folder in [Paths.audio, Paths.transcripts, Paths.notes, CLI.workDir] {
            let attrs = try FileManager.default.attributesOfItem(atPath: folder.path)
            #expect((attrs[.posixPermissions] as? NSNumber)?.intValue == 0o700)
        }
        let dir = Paths.audio.appendingPathComponent("fixture")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        var meta = SessionMeta(id: "fixture", app: "Manual", title: "../PrivateTitle\nnotes_doc: injected",
                               auto: false, started: Date(), status: "done", transcript: "../outside.md")
        meta.save(dir)
        #expect(SessionMeta.load(dir) == nil)
        meta.transcript = nil
        Profile.save(name: "Alex", about: "")
        let file = try TranscriptBuilder.write(meta: meta, segments: [], words: 0, duration: 1)
        #expect(Paths.isTranscript(file))
        let text = try String(contentsOf: Paths.transcripts.appendingPathComponent(file), encoding: .utf8)
        #expect(!text.contains("\nnotes_doc:"))
        meta.transcript = file
        meta.save(dir)
        #expect(SessionMeta.load(dir)?.transcript == file)
        do {
            _ = try await CLI.run("/bin/sh", ["-c", "cat >&2; echo PrivateReply; exit 1"], stdin: "PrivateMeeting")
            Issue.record("Expected the fixture to exit with an error")
        } catch {
            #expect(!error.localizedDescription.contains("Private"))
        }
        #expect(!FileManager.default.fileExists(atPath: CLI.workDir.appendingPathComponent("notes-doc-last.json").path))
    }
}

@Test func privateNotesTransport() throws {
    for address in ["https://api.example.invalid/v1", "http://localhost:11434/v1", "http://127.0.0.1", "http://[::1]"] {
        #expect(APIConfig.validated(address) != nil)
    }
    for address in ["file:///test", "http://example.invalid", "http://localhost.example.invalid",
                    "https://user@example.invalid", "https://example.invalid/?key=test", "https://example.invalid/#fragment"] {
        #expect(APIConfig.validated(address) == nil)
    }
    let session = APIConfig.session
    #expect(session.configuration.urlCache == nil)
    #expect(session.configuration.httpCookieStorage == nil)
    let delegate = try #require(session.delegate as? APIConfig.NoRedirect)
    let url = try #require(URL(string: "https://first.invalid"))
    let request = URLRequest(url: url)
    let response = try #require(HTTPURLResponse(url: url, statusCode: 307, httpVersion: nil, headerFields: nil))
    delegate.urlSession(session, task: session.dataTask(with: request), willPerformHTTPRedirection: response,
                        newRequest: URLRequest(url: URL(string: "https://second.invalid")!)) { target in
        #expect(target == nil)
    }
    let body = Notes.modelText("---\ntitle: Picnic\nnotes_doc: private-link\naudio: private-path\n---\n## Transcript\nHello")
    #expect(body.contains("Picnic") && body.contains("Hello") && !body.contains("private"))
}

@Test func browserRosterScope() {
    #expect(!Participants.canSample(isBrowser: true, insidePage: false, role: "AXButton"))
    #expect(!Participants.canSample(isBrowser: true, insidePage: true, role: "AXTextField"))
    #expect(Participants.canSample(isBrowser: true, insidePage: true, role: "AXStaticText"))
    #expect(BrowserTabs.meeting([("https://example.invalid/?next=teams.microsoft.com", "Private")]) == nil)
    #expect(BrowserTabs.meeting([("https://meet.google.com/abc-defg-hij", "Meet - Picnic")])?.title == "Picnic")
}

@Test func onlyOneExactPage() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: directory) }
    let gate = PagePermission(directory: directory)
    let expected = ["title": "PrivateTitle", "markdown": "Fictional notes"]
    let settings = try gate.prepare(expected: expected, executable: "/Example's App/Earshot")
    #expect(!settings.contains("PrivateTitle"))
    #expect(try Data(contentsOf: gate.ticket).count == 32)
    func input(_ tool: String, _ fields: [String: String]) throws -> Data {
        try JSONSerialization.data(withJSONObject: ["hook_event_name": "PreToolUse", "tool_name": tool, "tool_input": fields])
    }
    #expect(try !gate.consume(input("Other", expected)))
    #expect(try !gate.consume(input(NotesDoc.batchTool, ["title": "Different"])))
    let event = try input(NotesDoc.batchTool, expected)
    #expect(gate.consume(event))
    #expect(!gate.consume(event))
}
