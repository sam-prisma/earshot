import AVFAudio
import SwiftUI
import UniformTypeIdentifiers

final class NotesWindow {
    static let shared = NotesWindow()
    private var window: NSWindow?

    private func importLegacy(_ text: String, _ url: URL) -> NotesPage? {
        guard !FileManager.default.fileExists(atPath: NotesPage.archive(url).path),
              let entry = TranscriptBuilder.recent(Int.max).first(where: { $0.file.path == url.path }),
              !entry.id.isEmpty, !entry.id.contains("/"), ![".", ".."].contains(entry.id) else { return nil }
        let folder = Paths.audio.appendingPathComponent(entry.id)
        guard let meta = SessionMeta.load(folder), meta.transcript == url.lastPathComponent,
              let n = NotesDoc.loadNotes(folder: folder) else { return nil }
        let owner = Profile.load().name, names = meta.speakerNames ?? [:]
        var record = SpeakerRecord.legacy(text, owner: owner, names: names)
        record.modelNotes = n
        let page = NotesPage(meta: meta, owner: owner, notes: n, names: names, model: "Earshot",
                             speakers: record, revision: UUID())
        do { try page.save(url); return page } catch { return nil }
    }

    func show(_ url: URL, message: String = "") {
        guard url.deletingLastPathComponent().standardizedFileURL.path == Paths.transcripts.standardizedFileURL.path,
              url.pathExtension == "md" else { return }
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return }
        guard let page = (try? NotesPage.load(url)) ?? importLegacy(text, url) else {
            NSWorkspace.shared.open(url)
            return
        }
        let model = ReaderModel(page: page, url: url, text: text)
        model.message = message
        let host = NSHostingController(rootView: ReaderView(model: model))
        let w = window ?? NSWindow(contentRect: .init(x: 0, y: 0, width: 760, height: 780),
                                   styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
        let size = w.contentLayoutRect.size
        w.isReleasedWhenClosed = false
        w.title = page.title
        w.sharingType = .none
        w.contentViewController = host
        w.setContentSize(size)
        if window == nil { w.center() }
        window = w
        w.presentInFront()
    }
}

final class ReaderModel: ObservableObject {
    let url: URL
    @Published var page: NotesPage
    @Published var text: String
    @Published var tab = 0
    @Published var message = ""
    @Published var draft = SpeakerEdits()
    @Published var busy = false
    @Published var editingMessage = false
    @Published var followUp = ""
    @Published var playing: String?
    private var player: AVAudioPlayer?
    private(set) var words: [String] = []
    var folder: URL { Paths.audio.appendingPathComponent(page.meta.id) }

    func refresh() {
        draft = page.speakers?.edits ?? SpeakerEdits()
        let hits = SpeakerRecord.matches(text)
        let source = text as NSString
        words = hits.enumerated().map { i, hit in
            let a = NSMaxRange(hit.range), b = i + 1 < hits.count ? hits[i + 1].range.location : source.length
            return source.substring(with: NSRange(location: a, length: b - a)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    func stop() {
        player?.stop()
        player = nil
        playing = nil
    }

    func play(_ label: String) {
        let current = playing
        stop()
        guard label != current, let clip = page.speakers?.clip(for: label, folder: folder) else { return }
        do {
            let audio = try AVAudioPlayer(contentsOf: clip.url)
            audio.currentTime = clip.start
            guard audio.play() else { throw NotesError("Couldn’t play this clip.") }
            player = audio
            playing = label
            DispatchQueue.main.asyncAfter(deadline: .now() + clip.length) { [weak self, weak audio] in
                if self?.player === audio { self?.stop() }
            }
        } catch { message = "Couldn’t play this clip." }
    }

    func save(undo: Bool = false) {
        guard !busy else { return }
        stop()
        busy = true
        var changes = draft
        for (key, value) in changes.names {
            let name = Notes.clean(value, max: 40)
            changes.names[key] = name.isEmpty ? key : name
        }
        Task { @MainActor in
            defer { busy = false }
            do {
                page = try await Pipeline.shared.edit(url, revision: page.revision, change: undo ? nil : changes)
                text = try String(contentsOf: url, encoding: .utf8)
                refresh()
                followUp = ""
                message = undo ? "Last change undone" : "Speakers saved"
            } catch { message = error.localizedDescription }
        }
    }

    init(page: NotesPage, url: URL, text: String) {
        self.page = page
        self.url = url
        self.text = text
        refresh()
    }

    var link: String? { NotesDoc.link(in: text) }

    func makeFollowUp() {
        if !followUp.isEmpty { editingMessage = true; return }
        busy = true
        message = "Drafting with " + NotesProvider.current.label + "…"
        Task { @MainActor in
            defer { busy = false }
            do {
                let latest = try NotesPage.load(url)
                guard latest.revision == page.revision else { throw NotesError("Notes changed. Reopen this call before drafting.") }
                followUp = try await FollowUp.draft(latest)
                message = ""
                editingMessage = true
            } catch {
                message = (error as? NotesError)?.message ?? "Couldn’t draft the message. Check your notes provider."
            }
        }
    }

    func export() {
        let save = NSSavePanel()
        save.allowedContentTypes = [.pdf]
        save.nameFieldStringValue = String(page.filename.dropLast(3)) + ".pdf"
        guard save.runModal() == .OK, let url = save.url else { return }
        do { try page.pdf().write(to: url, options: .atomic); message = "PDF saved" }
        catch { message = error.localizedDescription }
    }
}

struct ReaderView: View {
    @ObservedObject var model: ReaderModel
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Picker("View", selection: $model.tab) {
                    Text("Notes").tag(0)
                    Text("Transcript").tag(1)
                    Text("Speakers").tag(2)
                }.labelsHidden().pickerStyle(.segmented).fixedSize()
                Spacer()
                if model.tab == 0, model.page.notes != nil {
                    Button("Draft follow-up") { model.makeFollowUp() }
                        .help("Ask your notes provider for a message you can edit and copy")
                }
                Button { model.page.copy(); model.message = "Notes copied" } label: {
                    Label("Copy", systemImage: "doc.on.doc")
                }.help("Copy formatted notes without the transcript")
                Button { model.export() } label: { Label("Save as PDF", systemImage: "arrow.down.doc") }
            }.padding(.horizontal, 24).padding(.vertical, 14)
            if model.tab == 0, let link = model.link, let url = URL(string: link) {
                HStack(spacing: 12) {
                    Image(systemName: "link")
                    Text("Claude page").fontWeight(.medium)
                    Text("Share access in Claude").foregroundStyle(.secondary)
                    Spacer()
                    Button("Copy link") { NotesDoc.copy(link); model.message = "Link copied" }
                    Button("Open Claude page") { NSWorkspace.shared.open(url) }
                }.padding(.horizontal, 24).padding(.bottom, 12)
            }
            Divider()
            if !model.message.isEmpty { Text(model.message).foregroundStyle(.secondary).padding(.top, 8) }
            ScrollView {
                if model.tab == 0 {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(model.page.rows.enumerated()), id: \.offset) { _, row in
                            line(row)
                        }
                    }.textSelection(.enabled).frame(maxWidth: 640, alignment: .leading).padding(36)
                        .frame(maxWidth: .infinity)
                } else if let record = model.page.speakers {
                    if model.tab == 2 { speakerFields(record) }
                    else { transcript(record) }
                }
            }.background(Color(nsColor: .textBackgroundColor))
            if let record = model.page.speakers, model.tab != 0 {
                Divider()
                HStack {
                    Button("Undo last change") { model.save(undo: true) }
                        .disabled(record.history.isEmpty || model.draft != record.edits)
                    Spacer()
                    Button("Cancel") { model.draft = record.edits }.disabled(model.draft == record.edits)
                    Button("Save changes") { model.save() }.buttonStyle(.borderedProminent)
                        .disabled(model.draft == record.edits)
                }.padding(18)
            }
        }.frame(minWidth: 650, minHeight: 440).disabled(model.busy)
            .sheet(isPresented: $model.editingMessage) { FollowUpEditor(model: model) }
            .onReceive(NotificationCenter.default.publisher(for: .earshotTranscriptsChanged)) { _ in
                if let text = try? String(contentsOf: model.url, encoding: .utf8), NotesDoc.link(in: text) != nil {
                    model.text = text
                }
            }
            .onDisappear { model.stop() }
            .onChange(of: model.tab) { _, _ in model.stop(); model.message = "" }
    }

    func speakerFields(_ record: SpeakerRecord) -> some View {
        let listed = model.page.notes?.participants ?? []
        let invited = model.page.meta.invited ?? []
        let roster = Participants.suggestions(model.page.meta.roster, owner: model.page.owner, context: listed + invited)
        let guests = Participants.others(invited, owner: model.page.owner, context: listed + roster)
        return VStack(alignment: .leading, spacing: 14) {
            Text("Who was speaking?").font(.system(size: 25, weight: .bold))
            Text("Use the same name to merge voices. To move just one line, choose its speaker in Transcript.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if !guests.isEmpty {
                Text("Calendar invitees").fontWeight(.semibold)
                Text(guests.joined(separator: ", ")).textSelection(.enabled)
                Text("An invitation doesn’t confirm attendance. Choose a name only if you recognize the voice.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            ForEach(record.labels, id: \.self) { key in
                Divider()
                HStack(spacing: 12) {
                    if record.clip(for: key, folder: model.folder) != nil {
                        Button { model.play(key) } label: {
                            Image(systemName: model.playing == key ? "stop.fill" : "play.fill").frame(width: 18, height: 22)
                        }.accessibilityLabel(model.playing == key ? "Stop clip" : "Play \(key)")
                    }
                    Text(key == record.originalOwner ? "You" : key).frame(width: 100, alignment: .leading)
                    TextField("Name", text: Binding(get: { model.draft.names[key] ?? record.name(key) },
                                                   set: { model.draft.names[key] = $0 }))
                        .textFieldStyle(.roundedBorder).controlSize(.large).accessibilityLabel("Name for \(key)")
                    if !roster.isEmpty || !guests.isEmpty {
                        Menu("Choose name") {
                            if !guests.isEmpty {
                                Section("Calendar invitees") {
                                    ForEach(guests, id: \.self) { person in
                                        Button(person) { model.draft.names[key] = person }
                                    }
                                }
                            }
                            if !roster.isEmpty { Text("Call window") }
                            ForEach(roster, id: \.self) { person in
                                Button(person) { model.draft.names[key] = person }
                            }
                        }.fixedSize().accessibilityLabel("Suggestions for \(key)")
                    }
                }
            }
        }.padding(36).frame(maxWidth: 700)
    }

    func transcript(_ record: SpeakerRecord) -> some View {
        let labels = record.labels
        return LazyVStack(alignment: .leading, spacing: 18) {
            ForEach(record.lines.indices, id: \.self) { index in
                let original = record.lines[index].label
                let key = model.draft.moves[index] ?? original
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Menu(model.draft.names[key] ?? record.name(key)) {
                            ForEach(labels, id: \.self) { label in
                                Button("\(record.name(label)) (\(label))") {
                                    model.draft.moves[index] = label == original ? nil : label
                                }
                            }
                        }.fixedSize().accessibilityLabel("Change speaker at " + record.lines[index].timestamp)
                        Text(record.lines[index].timestamp).monospacedDigit().foregroundStyle(.secondary)
                    }
                    if model.words.indices.contains(index) {
                        Text(verbatim: model.words[index]).textSelection(.enabled).font(.system(size: 15)).lineSpacing(3)
                    }
                }
            }
        }.padding(32).frame(maxWidth: 700)
    }

    @ViewBuilder func line(_ row: NotesPage.Row) -> some View {
        switch row.kind {
        case .title:
            Text(row.text).font(.system(size: 29, weight: .bold)).padding(.bottom, 10).accessibilityAddTraits(.isHeader)
        case .context:
            Text(row.text).foregroundStyle(.secondary).padding(.bottom, 4)
        case .heading:
            Text(row.text).font(.system(size: 18, weight: .semibold)).padding(.top, 24).padding(.bottom, 3)
                .accessibilityAddTraits(.isHeader)
        case .summary:
            Text(row.text).font(.system(size: 16)).lineSpacing(4).padding(.top, 17)
        default:
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                if row.kind == .task {
                    Image(systemName: "square").foregroundStyle(Color.accentColor).accessibilityHidden(true)
                } else { Text("•").foregroundStyle(.secondary) }
                Text(row.text).lineSpacing(3)
            }.font(.system(size: 15)).padding(.leading, row.kind == .detail ? 24 : 0).padding(.top, 7)
        }
    }
}

struct FollowUpEditor: View {
    @ObservedObject var model: ReaderModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Follow-up message").font(.title2.bold())
            Text("Check names and dates, then copy the message. Earshot never sends it.")
                .foregroundStyle(.secondary)
            TextEditor(text: $model.followUp)
                .font(.system(size: 15)).lineSpacing(4).padding(10)
                .scrollContentBackground(.hidden)
                .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 9))
                .overlay(RoundedRectangle(cornerRadius: 9).stroke(Color.secondary.opacity(0.22)))
                .accessibilityLabel("Edit message")
            HStack {
                Button("Close") { model.editingMessage = false }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("Copy message") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(model.followUp, forType: .string)
                    model.editingMessage = false
                    model.message = "Message copied"
                }.buttonStyle(.borderedProminent).disabled(model.followUp.isEmpty)
            }
        }.frame(width: 502, height: 330).padding(24)
    }
}
