import AppKit
import SwiftUI
import Testing
@testable import Earshot

/// Native menus are drawn by the window server only when shown. Lay out the
/// populated NSMenu rows locally so the fixture never opens a real status item.
private struct MenuPreview: View {
    let menu: NSMenu
    var width: CGFloat = 288
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(menu.items, id: \.self) { row in
                if row.isSeparatorItem {
                    Divider().padding(.vertical, 5)
                } else if row.view != nil {
                    Text(row.title).font(.system(size: 12)).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true).padding(.vertical, 3)
                } else {
                    HStack {
                        Text(row.title).foregroundStyle(row.action == nil && row.submenu == nil ? .secondary : .primary)
                        Spacer()
                        if row.submenu != nil { Image(systemName: "chevron.right").font(.caption.bold()) }
                        if row.keyEquivalent == "," { Text("⌘,").foregroundStyle(.secondary) }
                    }.frame(height: 24)
                }
            }
        }.padding(.horizontal, 16).padding(.vertical, 9).frame(width: width)
            .background(Color(nsColor: .windowBackgroundColor))
    }
}

extension ScratchCalls {
    @Test @MainActor func renderPreviews() async throws {
        guard ProcessInfo.processInfo.environment["EARSHOT_RENDER_FIXTURE"] == "1" else { return }
        let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let output = repo.appendingPathComponent(".build/delivery/round-4")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let suite = "RenderTests." + UUID().uuidString
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        let old = (Paths.scratch, Settings.d)
        Paths.scratch = root
        Settings.d = try #require(UserDefaults(suiteName: suite))
        defer {
            Settings.d.removePersistentDomain(forName: suite)
            (Paths.scratch, Settings.d) = old
            try? FileManager.default.removeItem(at: root)
        }
        Settings.registerDefaults()
        Settings.d.set(false, forKey: "readParticipants")
        Paths.ensure()
        _ = NSApplication.shared
        let icon = try #require(NSImage(contentsOf: repo.appendingPathComponent("Resources/AppIcon.icns")))
        var page = samplePage()
        page.meta.invited = ["Maya Chen", "Theo Park", "Robin Dale"]
        Settings.d.set("local", forKey: "notesProvider")
        Settings.d.set("claude", forKey: "whenNotesReady")
        let folder = Paths.audio.appendingPathComponent(page.meta.id)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for track in ["me", "them"] { try Data().write(to: folder.appendingPathComponent(track + ".caf")) }
        page.speakers = SpeakerRecord(lines: [
            .init(label: "Alex Reed", start: 1, end: 4, track: "me"),
            .init(label: "Speaker 1", start: 5, end: 10, track: "them"),
            .init(label: "Speaker 2", start: 11, end: 18, track: "them")],
            originalOwner: page.owner, modelNotes: page.notes, modelNames: page.names)
        let fixture = Paths.transcripts.appendingPathComponent("fixture.md")
        let link = "https://claude.ai/artifact/fictional"
        let text = "---\nnotes_doc: \"\(link)\"\n---\n"
        try text.write(to: fixture, atomically: true, encoding: .utf8)
        let model = ReaderModel(page: page, url: fixture, text: text)
        model.followUp = try await FollowUp.draft(page) { _, facts, _ in
            #expect(facts.contains("Thursday") && facts.contains("Friday"))
            return Data(#"{"message":"Thanks everyone! We agreed to use one foldout map for all six routes.\n\nAlex will send the revised map by Thursday, Maya will confirm the print date by Friday and Theo will check the river crossing.\n\nCan the library host a pickup point?"}"#.utf8)
        }
        let doc = NotesDoc.markdown(try #require(page.notes), meta: page.meta, owner: page.owner, names: page.names)
        let local = doc.markdown.replacingOccurrences(of: "<?claude block asof?>", with: doc.date)
            .replacingOccurrences(of: "<?claude block me?>", with: page.owner)
        try doc.markdown.write(to: output.appendingPathComponent("page-content.md"), atomically: true, encoding: .utf8)
        let menu = NSMenu()
        let app = AppController()
        let provider = NSMenuItem(title: "Notes: On this Mac", action: nil, keyEquivalent: "")
        provider.submenu = NSMenu()
        let entry: [String: String] = ["id": page.meta.id, "title": page.title, "notes_doc": link, "file": "Transcripts/fixture.md",
                                       "started": Fmt.iso.string(from: Date())]
        let personal = SessionMeta(id: "fixture-personal", app: "FaceTime", title: "Weekend plans", auto: false,
                                   started: Date(), ended: Date(), status: "done", notes: "done")
        let personalFolder = Paths.audio.appendingPathComponent(personal.id)
        try FileManager.default.createDirectory(at: personalFolder, withIntermediateDirectories: true)
        personal.save(personalFolder)
        try NotesDoc.saveNotes(try #require(page.notes), folder: personalFolder)
        let localEntry = ["id": personal.id, "title": "Weekend plans", "file": "Transcripts/weekend.md",
                     "started": Fmt.iso.string(from: personal.started)]
        try (JSONEncoder().encode(entry) + Data("\n".utf8) + JSONEncoder().encode(localEntry)).write(to: Paths.index)
        app.populate(menu, status: "Ready", recording: false, micOff: false,
                     unavailable: false, providerMenu: provider)
        let submenu = try #require(menu.item(withTitle: "Claude page")?.submenu)
        #expect(submenu.items.contains { $0.title.hasPrefix("Make Claude page") && ($0.representedObject as? String) == personal.id })
        #expect(submenu.items.contains { $0.title.hasPrefix("Copy Claude page link") })
        let settings = SettingsModel(app: nil, previewVersion: "Earshot 0.11.1 (build 12)")
        settings.calendarNames = true
        for dark in [false, true] {
            let mode: ColorScheme = dark ? .dark : .light
            func render<V: View>(_ view: V, _ name: String, _ width: CGFloat, _ height: CGFloat? = nil) async throws {
                let content = view.frame(width: width, height: height)
                    .background(Color(nsColor: .windowBackgroundColor))
                    .environment(\.colorScheme, mode).environment(\.controlActiveState, .key).defaultAppStorage(Settings.d)
                let host = NSHostingView(rootView: content)
                let size = NSSize(width: width, height: height ?? ceil(host.fittingSize.height))
                let rect = NSRect(origin: .zero, size: size)
                let window = NSWindow(contentRect: rect, styleMask: .borderless, backing: .buffered, defer: false)
                window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                window.sharingType = .none
                window.contentView = host
                window.setContentSize(size)
                host.frame = rect
                host.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(280))
                host.displayIfNeeded()
                let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: rep)
                let data = try #require(rep.representation(using: .png, properties: [:]))
                try data.write(to: output.appendingPathComponent(name + (dark ? "-dark" : "") + ".png"))
                #expect(!window.isVisible)
            }
            try await render(PromptView(icon: icon, question: "Record this Zoom call?", detail: "Tell everyone before recording.",
                                        yes: "Record", no: "Not this call", answer: { _ in }), "ask", 380)
            let menuWithPages = HStack(alignment: .top, spacing: 4) {
                MenuPreview(menu: menu).clipShape(RoundedRectangle(cornerRadius: 10))
                MenuPreview(menu: submenu, width: 366).clipShape(RoundedRectangle(cornerRadius: 10)).padding(.top, 162)
            }.padding(12).background(Color.secondary.opacity(0.12))
            try await render(menuWithPages, "menu", 682)
            model.tab = 0
            try await render(ReaderView(model: model), "notes-window", 760, 780)
            model.tab = 2
            model.draft.names["Speaker 1"] = "Maya Chen"
            try await render(ReaderView(model: model), "speakers", 760, 575)
            try await render(NotesPane(model: settings), "settings", 590, 820)
            try await render(SpeakersPane(model: settings), "calendar", 590, 720)
            try await render(FollowUpEditor(model: model), "follow-up", 550, 378)
            try await render(PagePreview(markdown: local), "claude-page", 680)
        }
        try page.pdf().write(to: output.appendingPathComponent("sample-notes.pdf"))
    }
}

/// Render the exact outgoing Markdown locally. Claude supplies its own chrome.
private struct PagePreview: View {
    let markdown: String
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            ForEach(Array(markdown.components(separatedBy: "\n").enumerated()), id: \.offset) { _, raw in
                if raw.hasPrefix("# ") {
                    Text(raw.dropFirst(2)).font(.system(size: 30, weight: .bold)).padding(.bottom, 5)
                } else if raw.hasPrefix("## ") {
                    Text(raw.dropFirst(3)).font(.system(size: 19, weight: .semibold)).padding(.top, 14)
                } else if raw == "---" {
                    Divider().padding(.top, 12)
                } else if !raw.isEmpty {
                    let item = raw.hasPrefix("- ")
                    let text = item ? String(raw.dropFirst(2)) : raw
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        if item { Text("•").foregroundStyle(.secondary) }
                        Text((try? AttributedString(markdown: text)) ?? AttributedString(text))
                            .fixedSize(horizontal: false, vertical: true)
                    }.padding(.leading, raw.hasPrefix("  ") ? 16 : 0)
                     .foregroundStyle(raw.hasPrefix("*Notes drafted") ? Color.secondary : Color.primary)
                }
            }
        }.font(.system(size: 15)).frame(maxWidth: .infinity, alignment: .leading)
            .padding(42).background(Color(nsColor: .textBackgroundColor))
    }
}
