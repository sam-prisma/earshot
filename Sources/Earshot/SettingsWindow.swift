import Combine
import AppKit
import SwiftUI

/// Earshot's settings window: everything the menu doesn't need to show. Values live where they always did
/// (UserDefaults, Profile.txt, Vocabulary.txt, the keychain), so the files still work by hand.
final class SettingsWindow {
    static let shared = SettingsWindow()
    private var window: NSWindow?
    weak var app: AppController?
    private var model: SettingsModel?

    func show(_ pane: SettingsPane = .general) {
        if window == nil {
            let m = SettingsModel(app: app)
            model = m
            let host = NSHostingController(rootView: SettingsView(model: m))
            let w = NSWindow(contentViewController: host)
            w.title = "Earshot Settings"
            w.styleMask = [.titled, .closable, .miniaturizable, .fullSizeContentView]
            w.titlebarAppearsTransparent = true
            w.toolbarStyle = .unified
            w.setContentSize(NSSize(width: 760, height: 540))
            w.isReleasedWhenClosed = false
            w.center()
            w.setFrameAutosaveName("EarshotSettings")
            window = w
        }
        model?.pane = pane
        model?.reloadFiles()
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
    }
}

extension SettingsWindow {
    /// Test helper: shows each pane and writes a PNG of the window's content.
    @MainActor func shootAll(to dir: URL) async {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for pane in SettingsPane.allCases {
            show(pane)
            try? await Task.sleep(nanoseconds: 700_000_000)
            guard let view = window?.contentView?.superview ?? window?.contentView,
                  let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { continue }
            view.cacheDisplay(in: view.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent("\(pane.rawValue).png"))
        }
    }
}

enum SettingsPane: String, CaseIterable, Identifiable {
    case general, notes, speakers, you, vocabulary
    var id: String { rawValue }
    var title: String {
        switch self {
        case .general: return "General"
        case .notes: return "Notes"
        case .speakers: return "Speakers"
        case .you: return "You"
        case .vocabulary: return "Vocabulary"
        }
    }
    var icon: String {
        switch self {
        case .general: return "gearshape"
        case .notes: return "text.alignleft"
        case .speakers: return "person.2.wave.2"
        case .you: return "person.crop.circle"
        case .vocabulary: return "character.book.closed"
        }
    }
}

/// Live state for the window. Plain settings bind through @AppStorage in the views; this holds what needs code.
final class SettingsModel: ObservableObject {
    weak var app: AppController?
    @Published var launchAtLogin = LoginAgent.enabled
    @Published var accessibility = Participants.trusted
    @Published var voiceSaved = Voiceprint.exists
    @Published var profileName = ""
    @Published var profileAbout = ""
    @Published var vocabulary = ""
    @Published var apiKeyField = ""
    @Published var apiModels: [String] = Settings.d.stringArray(forKey: "apiModels") ?? []
    @Published var apiStatus = ""
    @Published var redoStatus = ""
    @Published var pane: SettingsPane = .general
    @Published var learning = false
    @Published var profileSaved = true
    @Published var vocabSaved = true
    let learn = LearnVoiceModel()

    init(app: AppController?) {
        self.app = app
        reloadFiles()
    }

    func reloadFiles() {
        let p = Profile.load()
        profileName = p.name
        profileAbout = p.about
        Vocabulary.ensureFile()
        vocabulary = (try? String(contentsOf: Vocabulary.url, encoding: .utf8)) ?? ""
        accessibility = Participants.trusted
        voiceSaved = Voiceprint.exists
        launchAtLogin = LoginAgent.enabled
    }

    func saveProfile() { Profile.save(name: profileName, about: profileAbout) }
    func saveVocabulary() { try? vocabulary.write(to: Vocabulary.url, atomically: true, encoding: .utf8) }

    func setLaunchAtLogin(_ on: Bool) {
        app?.setLaunchAtLogin(on)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self.launchAtLogin = LoginAgent.enabled }
    }

    func saveAPIKey() {
        let k = apiKeyField.trimmingCharacters(in: .whitespaces)
        guard !k.isEmpty else { return }
        APIConfig.setKey(k, for: URL(string: APIConfig.baseURL))
        apiKeyField = ""
        apiStatus = "Key saved in your keychain for this address."
    }

    func refreshModels() {
        apiStatus = "Asking the server for its models…"
        Task {
            await ModelCatalog.refreshAPIModels()
            let list = Settings.d.stringArray(forKey: "apiModels") ?? []
            await MainActor.run {
                self.apiModels = list
                self.apiStatus = list.isEmpty ? "The server didn't list any models. Type the model name instead." : "\(list.count) models found."
            }
        }
    }

    var apiKeySaved: Bool { APIConfig.key(for: URL(string: APIConfig.baseURL)) != nil }
}

struct SettingsView: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        let selection = model.pane
        return NavigationSplitView {
            List(SettingsPane.allCases, selection: Binding(get: { model.pane }, set: { if let s = $0 { model.pane = s } })) { pane in
                Label(pane.title, systemImage: pane.icon).tag(pane)
            }
            .navigationSplitViewColumnWidth(min: 170, ideal: 180, max: 200)
        } detail: {
            Group {
                switch selection {
                case .general: GeneralPane(model: model)
                case .notes: NotesPane(model: model)
                case .speakers: SpeakersPane(model: model)
                case .you: YouPane(model: model)
                case .vocabulary: VocabularyPane(model: model)
                }
            }
            .frame(minWidth: 520, minHeight: 480)
            .navigationTitle(selection.title)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.accessibility = Participants.trusted
            model.voiceSaved = Voiceprint.exists
        }
    }
}

// MARK: - Panes

private struct Note: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View { Text(text).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
}

struct GeneralPane: View {
    @ObservedObject private var updates = Updates.shared
    @AppStorage("automaticUpdates") private var automaticUpdates = true
    @ObservedObject var model: SettingsModel
    @AppStorage("autoRecord") private var autoRecord = true
    @AppStorage("recordingReminders") private var reminders = true
    @AppStorage("recentCount") private var recentCount = 3
    @AppStorage("keepAudioDays") private var keepAudioDays = 30
    @AppStorage("speechEngine") private var speechEngine = "parakeet"
    @AppStorage("echoCancel") private var echoCancel = true

    var body: some View {
        Form {
            Section {
                HStack {
                    Text("Earshot \(Updates.version) (build \(Updates.build))")
                    Spacer()
                    Button("Check for Updates…") { updates.check() }.disabled(updates.working || updates.waiting)
                }
                Toggle("Check for updates automatically", isOn: $automaticUpdates)
                if let offer = updates.offer {
                    Text("Earshot \(offer.version) is available").bold()
                    Note(offer.summary)
                    if updates.waiting {
                        Button("Cancel Installation") { updates.cancelWait() }
                    } else if !updates.working {
                        Button("Install Update") { updates.requestInstall() }
                        Note("If you’re on a call, recording or processing notes, installation waits until you finish.")
                    }
                }
                if !updates.message.isEmpty {
                    HStack {
                        if updates.working { ProgressView().controlSize(.small) }
                        Note(updates.message)
                    }
                }
            } header: { Text("Updates") }

            Section {
                Toggle("Record calls automatically", isOn: $autoRecord)
                    .onChange(of: autoRecord) { _, _ in model.app?.refreshIcon() }
                Note("Starts when Zoom, Teams, Meet, Slack, FaceTime or another call app is using your mic, and stops when the call ends. Nothing joins the call.")
                Toggle("Remind me when recording is off", isOn: $reminders)
                    .onChange(of: reminders) { _, on in ReminderAgent.configure(on) }
                Note("A background helper checks for calls even after you quit. It stays quiet during a pause. Only you can turn recording back on.")
            } header: { Text("Recording") }

            Section {
                Picker("Speech engine", selection: $speechEngine) {
                    Text("Parakeet (recommended)").tag("parakeet")
                    Text("Apple").tag("apple")
                }
                Note("Both run on this Mac and are free. Parakeet heard work terms more accurately in tests and is faster; it downloads once (about 450 MB). English only, so other languages use Apple.")
                Toggle("Remove call audio from my mic", isOn: $echoCancel)
                Note("When you use speakers instead of headphones, your mic also hears the call. Earshot removes that echo after the call, so other people's words aren't written under your name. Your original recording is kept, and if the cleanup takes too much of your own voice, Earshot uses the original.")
            } header: { Text("Transcription") }

            Section {
                Picker("Recent calls in the menu", selection: $recentCount) {
                    Text("None").tag(0)
                    ForEach([3, 5, 8], id: \.self) { Text("\($0)").tag($0) }
                }
                Picker("Keep call audio", selection: $keepAudioDays) {
                    Text("7 days").tag(7)
                    Text("30 days").tag(30)
                    Text("90 days").tag(90)
                    Text("Forever").tag(0)
                }
                Note("Transcripts and notes are kept forever. Older audio goes to the Trash.")
                LabeledContent("Saved in") {
                    HStack {
                        Text(Paths.root.path.replacingOccurrences(of: NSHomeDirectory(), with: "~")).foregroundStyle(.secondary)
                        Button("Show in Finder") { Paths.ensure(); NSWorkspace.shared.open(Paths.transcripts) }
                    }
                }
            } header: { Text("Transcripts") }

            Section {
                Toggle("Open Earshot at login", isOn: Binding(get: { model.launchAtLogin }, set: { model.setLaunchAtLogin($0) }))
                Note("Earshot also restarts after a crash.")
                HStack {
                    Button("Check Permissions") { model.app?.showPermissions() }
                    Button("Open Log") { NSWorkspace.shared.open(Log.url) }
                }
            } header: { Text("Startup") }
        }
        .formStyle(.grouped)
    }
}

struct NotesPane: View {
    @ObservedObject var model: SettingsModel
    @AppStorage("notesEnabled") private var notesEnabled = true
    @AppStorage("notesProvider") private var provider = NotesProvider.claude.rawValue
    @AppStorage("notesModel") private var claudeModel = "sonnet"
    @AppStorage("codexModel") private var codexModel = ""
    @AppStorage("apiModel") private var apiModel = ""
    @AppStorage("apiBaseURL") private var apiBase = ""

    private var current: NotesProvider { NotesProvider(rawValue: provider) ?? .claude }

    private var modelBinding: Binding<String> {
        switch current {
        case .claude: return $claudeModel
        case .codex: return Binding(get: { codexModel.isEmpty ? NotesProvider.codex.model : codexModel }, set: { codexModel = $0 })
        case .api: return $apiModel
        }
    }

    var body: some View {
        Form {
            Section {
                Toggle("Write notes after each call", isOn: $notesEnabled)
                Note("Transcripts are always made on this Mac. For notes, the provider below receives the transcript, profile, vocabulary and names from the call window.")
            }

            Section {
                Note("To make a private Claude Doc for one call, choose Claude Docs in the menu or Make Claude Doc on the notes notification. Claude Code sends the notes, including names and call details, to its signed-in claude.ai account. The Doc excludes the transcript and audio. Use Copy Notes Link when it’s ready. Share access in Claude.")
                if let problem = NotesDoc.problem {
                    Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                }
            } header: { Text("Sharing") }

            Section {
                Picker("Notes by", selection: $provider) {
                    ForEach(NotesProvider.allCases, id: \.rawValue) { p in Text(p.label).tag(p.rawValue) }
                }
                .pickerStyle(.radioGroup)
                if let problem = current.problem, current != .api {
                    Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                }
                Note(providerNote)
            } header: { Text("Who writes the notes") }

            Section {
                let choices = ModelCatalog.choices(current)
                if !choices.isEmpty {
                    Picker("Model", selection: modelBinding) {
                        ForEach(choices, id: \.id) { c in
                            Text(c.note.isEmpty ? c.label : "\(c.label)  ·  \(c.note)").tag(c.id)
                        }
                        if !modelBinding.wrappedValue.isEmpty, !choices.contains(where: { $0.id == modelBinding.wrappedValue }) {
                            Text(modelBinding.wrappedValue).tag(modelBinding.wrappedValue)
                        }
                    }
                }
                TextField(choices.isEmpty ? "Model name" : "Or type any model name", text: modelBinding)
                    .textFieldStyle(.roundedBorder)
                Note(costNote)
            }

            if current == .api {
                Section {
                    TextField("Server address", text: $apiBase, prompt: Text("https://api.openai.com/v1"))
                        .textFieldStyle(.roundedBorder)
                    HStack {
                        Button("OpenAI") { apiBase = "https://api.openai.com/v1" }
                        Button("OpenRouter") { apiBase = "https://openrouter.ai/api/v1" }
                        Button("Ollama on this Mac") { apiBase = "http://localhost:11434/v1" }
                        Button("LM Studio") { apiBase = "http://localhost:1234/v1" }
                    }
                    .controlSize(.small)
                    HStack {
                        SecureField(model.apiKeySaved ? "Key saved for this address (type to replace)" : "API key (not needed for local servers)", text: $model.apiKeyField)
                            .textFieldStyle(.roundedBorder)
                            .onSubmit { model.saveAPIKey() }
                        Button("Save Key") { model.saveAPIKey() }.disabled(model.apiKeyField.isEmpty)
                    }
                    HStack {
                        Button("Find Models") { model.refreshModels() }.disabled(apiBase.isEmpty)
                        if !model.apiStatus.isEmpty { Text(model.apiStatus).font(.callout).foregroundStyle(.secondary) }
                    }
                } header: { Text("Server") }
            }

            Section {
                HStack {
                    Button("Redo Notes for Last Call") {
                        model.app?.redoLastNotes()
                        model.redoStatus = "Writing notes with \(current.modelLabel)…"
                    }
                    if !model.redoStatus.isEmpty { Text(model.redoStatus).font(.callout).foregroundStyle(.secondary) }
                }
                Note("Rewrites the notes and can correct speaker names and words in the transcript. Any existing Claude Doc stays unchanged.")
            }
        }
        .formStyle(.grouped)
    }

    private var providerNote: String {
        switch current {
        case .claude: return "Uses the Claude Code app you're signed into, so notes come out of your Claude plan. Nothing else to set up."
        case .codex: return "Uses the Codex CLI you're signed into, so notes come out of your ChatGPT plan. Codex runs with every tool turned off."
        case .api: return "Any OpenAI-compatible server: OpenAI, OpenRouter, or a local model on this Mac with Ollama or LM Studio."
        }
    }

    private var costNote: String {
        switch current {
        case .claude: return "Sonnet is the best balance. A 25-minute call measured about $0.11 at pay-as-you-go prices, Haiku about $0.01. On a Claude plan it comes out of your usage instead."
        case .codex: return "gpt-6.2-sol is the best balance. gpt-6-luna is quicker and lighter on your plan but sometimes gives a task to the wrong person."
        case .api: return "For a local model, pick one with at least 8B parameters; small ones miss next steps and names. Hosted: a mini or flash class model is plenty."
        }
    }
}

struct SpeakersPane: View {
    @ObservedObject var model: SettingsModel
    @AppStorage("diarize") private var diarize = true
    @AppStorage("splitMic") private var splitMic = true
    @AppStorage("readParticipants") private var readParticipants = true

    var body: some View {
        Form {
            Section {
                Toggle("Tell the other side's voices apart", isOn: $diarize)
                Note("Everyone else on the call becomes Speaker 1, 2, 3, even when several people share one laptop or room. A speaker gets a name only when the conversation makes it clear.")
                Toggle("Tell voices on my mic apart", isOn: $splitMic).disabled(!diarize)
                Note(model.voiceSaved ? "For people in the room with you. Your saved voice keeps your name; if it isn't recognised on a call, your whole mic stays yours."
                                      : "For people in the room with you. Needs your saved voice below; until then your whole mic is labelled as you.")
            } header: { Text("Voices") }

            Section {
                LabeledContent("Your voice") {
                    HStack {
                        Text(model.voiceSaved ? "Saved" : "Not saved yet").foregroundStyle(.secondary)
                        Button(model.voiceSaved ? "Learn Again" : "Learn My Voice") { model.learn.reset(); model.learning = true }
                        if model.voiceSaved {
                            Button("Forget") { Voiceprint.forget(); model.voiceSaved = false }
                        }
                    }
                }
                Note("Reading one short paragraph lets Earshot pick you out when others share your mic. Saved only on this Mac as numbers, not audio, and it improves after each call.")
            }

            Section {
                Toggle("Read names from the call window", isOn: $readParticipants)
                if readParticipants {
                    LabeledContent("Accessibility") {
                        if model.accessibility {
                            Label("Allowed", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                        } else {
                            Button("Allow…") { Participants.requestAccess() }
                        }
                    }
                }
                Note("During a call Earshot reads the participant names Zoom, Teams, Meet, Slack and others show on screen, so names in your notes are spelled right.")
            } header: { Text("Names") }
        }
        .formStyle(.grouped)
        .sheet(isPresented: $model.learning) {
            LearnVoiceSheet(m: model.learn, isRecording: model.app?.isRecording ?? false) { saved in
                model.learning = false
                if saved { model.voiceSaved = true }
            }
        }
    }
}

final class LearnVoiceModel: ObservableObject {
    @Published var recorder: Voiceprint.Recorder?
    @Published var seconds = 0
    @Published var status = ""
    @Published var working = false
    func reset() { recorder?.stop(); recorder?.cleanUp(); recorder = nil; seconds = 0; status = ""; working = false }
}

struct LearnVoiceSheet: View {
    @ObservedObject var m: LearnVoiceModel
    let isRecording: Bool
    let done: (Bool) -> Void
    private let timer = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Learn my voice").font(.title2.weight(.semibold))
            Text("Press Start, then read this aloud at your normal pace.").foregroundStyle(.secondary)
            Text(Voiceprint.readingText)
                .font(.title3)
                .lineSpacing(4)
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.05)))
            if isRecording {
                Note("Earshot is recording a call right now. Try again after it ends.")
            } else if !m.status.isEmpty {
                Text(m.status).font(.callout).foregroundStyle(.secondary)
            }
            HStack {
                Button("Cancel") { m.reset(); done(false) }
                Spacer()
                if m.recorder == nil {
                    Button("Start") { start() }
                        .keyboardShortcut(.defaultAction)
                        .disabled(m.working || isRecording)
                } else {
                    Text("Recording \(m.seconds)s").monospacedDigit().foregroundStyle(.red)
                    Button("Done") { finish() }
                        .keyboardShortcut(.defaultAction)
                        .disabled(m.seconds < 8)
                }
            }
        }
        .padding(24)
        .frame(width: 480)
        .onReceive(timer) { _ in if m.recorder != nil { m.seconds += 1; if m.seconds >= 40 { finish() } } }
    }

    private func start() {
        let r = Voiceprint.Recorder()
        do { try r.start(); m.recorder = r; m.seconds = 0; m.status = "" } catch { m.status = error.localizedDescription }
    }

    private func finish() {
        guard let r = m.recorder else { return }
        r.stop()
        m.recorder = nil
        m.working = true
        m.status = "Listening back…"
        Task {
            do {
                _ = try await Voiceprint.learn(from: r.url)
                r.cleanUp()
                await MainActor.run { m.working = false; done(true) }
            } catch {
                r.cleanUp()
                await MainActor.run { m.working = false; m.status = error.localizedDescription }
            }
        }
    }
}

struct YouPane: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        Form {
            Section {
                TextField("Your name", text: $model.profileName)
                    .textFieldStyle(.roundedBorder)
                    .onChange(of: model.profileName) { _, _ in model.profileSaved = false }
                Note("Your mic is labelled with this name in transcripts, and your own to-dos get a checkbox in the notes.")
            }
            Section {
                TextEditor(text: $model.profileAbout)
                    .font(.body)
                    .frame(minHeight: 180)
                    .onChange(of: model.profileAbout) { _, _ in model.profileSaved = false }
                Note("Optional. Your role, company, clients, projects and the people you work with. The notes model reads it to get names and context right.")
            } header: { Text("About you") }
            HStack {
                Spacer()
                Button("Save") { model.saveProfile(); model.profileSaved = true }
                    .keyboardShortcut("s", modifiers: .command)
                    .disabled(model.profileSaved)
            }
        }
        .formStyle(.grouped)
        .onDisappear { if !model.profileSaved { model.saveProfile() } }
    }
}

struct VocabularyPane: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        Form {
            Section {
                Note("Names and words your calls use, one per line. After each call the notes model uses them to fix misheard words in the transcript and spell the notes. To fix a word that keeps coming out wrong, write it as  heard -> meant  (for example: maia -> Maya). Lines starting with # are ignored.")
                TextEditor(text: $model.vocabulary)
                    .font(.body)
                    .frame(minHeight: 300)
                    .onChange(of: model.vocabulary) { _, _ in model.vocabSaved = false }
            } header: {
                HStack {
                    Text("Words to expect")
                    Spacer()
                    Button("Save") { model.saveVocabulary(); model.vocabSaved = true }
                        .keyboardShortcut("s", modifiers: .command)
                        .disabled(model.vocabSaved)
                }
            }
        }
        .formStyle(.grouped)
        .onDisappear { if !model.vocabSaved { model.saveVocabulary() } }
    }
}
