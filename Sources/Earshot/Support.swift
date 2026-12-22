import Darwin
import Foundation

// MARK: - Log

enum Log {
    static let dir: URL = {
        let d = Paths.scratch?.appendingPathComponent("Logs")
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/Earshot")
        Paths.makePrivate(d)
        return d
    }()
    static let url = dir.appendingPathComponent("earshot.log")
    private static let q = DispatchQueue(label: "earshot.log")
    private static let fmt: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.timeZone = .current
        return f
    }()

    static func info(_ s: String) {
        let now = Date()
        q.async {
            // Both processes rotate the same log. Lock a stable sibling, since rotation
            // replaces the log inode. Closing the descriptor releases the lock.
            let lock = open(dir.appendingPathComponent(".log.lock").path, O_CREAT | O_WRONLY | O_CLOEXEC, 0o600)
            guard lock >= 0 else { return }
            defer { close(lock) }
            while flock(lock, LOCK_EX) != 0 { if errno != EINTR { return } }
            rotateIfNeeded()
            let fd = open(url.path, O_WRONLY | O_CREAT | O_APPEND | O_CLOEXEC | O_NOFOLLOW, 0o600)
            guard fd >= 0 else { return }
            _ = fchmod(fd, 0o600)
            let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            let line = "\(fmt.string(from: now)) \(s)\n"
            try? file.write(contentsOf: Data(line.utf8))
            try? file.close()
        }
    }

    /// Waits for queued lines to reach the file. Call before the process exits.
    static func flush() { q.sync {} }

    private static func rotateIfNeeded() {
        guard let size = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? Int,
              size > 5_000_000 else { return }
        let old = dir.appendingPathComponent("earshot.1.log")
        _ = rename(url.path, old.path)
    }
}

// MARK: - Paths

enum Paths {
    /// `--root <folder>` (test helpers only) points everything at a scratch copy instead of the real data.
    static var scratch: URL? = {
        if let i = CommandLine.arguments.firstIndex(of: "--root"), let p = CommandLine.arguments.dropFirst(i + 1).first {
            return URL(fileURLWithPath: p)
        }
        return nil
    }()
    static var root: URL { scratch ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Documents/Earshot") }
    static var notes: URL { root.appendingPathComponent("Notes") }
    static var transcripts: URL { root.appendingPathComponent("Transcripts") }
    static var audio: URL { root.appendingPathComponent("Audio") }
    static var index: URL { root.appendingPathComponent("index.jsonl") }

    static func isLeaf(_ name: String) -> Bool {
        !name.isEmpty && ![".", ".."].contains(name) && !name.contains("/") && !name.contains("\0")
    }

    static func isTranscript(_ name: String) -> Bool { isLeaf(name) && name.hasSuffix(".md") }

    static func makePrivate(_ directory: URL) {
        let fm = FileManager.default
        try? fm.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let fd = open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { return }
        defer { close(fd) }
        _ = fchmod(fd, 0o700)
    }

    static func ensure() {
        // A test or utility root is supplied by the caller and might be shared.
        if scratch == nil { makePrivate(root) }
        for u in [transcripts, audio, notes] { makePrivate(u) }
    }
}

// MARK: - Settings

enum Settings {
    static var d = UserDefaults.standard

    static func registerDefaults() {
        RecordingMode.migrate(d)
        d.register(defaults: [
            "recordingReminders": true,
            "launchAtLogin": true,
            "keepAudioDays": 30,
            "minSeconds": 60.0,
            "minWords": 15,
            "locale": "en-US",
            "startHoldSeconds": 6.0,
            "endGraceSeconds": 45.0,
            "notesEnabled": true,
            "notesModel": "sonnet",
            "confirmQuit": true,
            "maintenanceSeconds": 3600.0,
            "retryBackoffSeconds": 10800.0,
            "splitMic": true,
            "speechEngine": "parakeet",
            "echoCancel": true,
            "recentCount": 3,
        ])
    }

    static var reminders: Bool { d.bool(forKey: "recordingReminders") }
    static var showInDock: Bool {
        get { d.bool(forKey: "showInDock") }
        set { d.set(newValue, forKey: "showInDock") }
    }
    static var mode: RecordingMode {
        get { RecordingMode(rawValue: d.string(forKey: "recordingMode") ?? "") ?? .ask }
        set { d.set(newValue.rawValue, forKey: "recordingMode") }
    }
    static var launchAtLogin: Bool {
        get { d.bool(forKey: "launchAtLogin") }
        set { d.set(newValue, forKey: "launchAtLogin") }
    }
    static var pausedUntil: Date? {
        get { d.object(forKey: "pausedUntil") as? Date }
        set { d.set(newValue, forKey: "pausedUntil") }
    }
    static var onboarded: Bool {
        get { d.bool(forKey: "onboarded") }
        set { d.set(newValue, forKey: "onboarded") }
    }
    static var notesEnabled: Bool {
        get { d.bool(forKey: "notesEnabled") }
        set { d.set(newValue, forKey: "notesEnabled") }
    }
    static var notesModel: String { d.string(forKey: "notesModel") ?? "sonnet" }
    static var splitMic: Bool {
        get { d.bool(forKey: "splitMic") }
        set { d.set(newValue, forKey: "splitMic") }
    }
    static var maintenanceSeconds: Double { max(30, d.double(forKey: "maintenanceSeconds")) }
    static var retryBackoffSeconds: Double { d.double(forKey: "retryBackoffSeconds") }
    static var confirmQuit: Bool { d.bool(forKey: "confirmQuit") }   // tests turn it off with defaults write
    static var minSeconds: Double { d.double(forKey: "minSeconds") }
    static var minWords: Int { d.integer(forKey: "minWords") }
    static var keepAudioDays: Int { d.integer(forKey: "keepAudioDays") }
    static var locale: String { d.string(forKey: "locale") ?? "en-US" }
    static var startHoldSeconds: Double { d.double(forKey: "startHoldSeconds") }
    static var endGraceSeconds: Double { d.double(forKey: "endGraceSeconds") }
}

// MARK: - Formatting helpers

enum Fmt {
    static let iso: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.timeZone = .current
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    static func sessionID(_ d: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd'T'HH-mm-ss"
        return f.string(from: d)
    }

    static func clock(_ seconds: Double) -> String {
        let s = max(0, Int(seconds.rounded(.down)))
        return String(format: "%02d:%02d:%02d", s / 3600, (s % 3600) / 60, s % 60)
    }

    static func short(_ seconds: Double) -> String {
        let s = max(0, Int(seconds))
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, (s % 3600) / 60, s % 60)
                         : String(format: "%d:%02d", s / 60, s % 60)
    }

    static func slug(_ s: String, max: Int = 48) -> String {
        let lowered = s.lowercased()
        var out = ""
        var lastDash = false
        for ch in lowered.unicodeScalars {
            if CharacterSet.alphanumerics.contains(ch) && ch.isASCII {
                out.unicodeScalars.append(ch)
                lastDash = false
            } else if !lastDash && !out.isEmpty {
                out.append("-")
                lastDash = true
            }
        }
        while out.hasSuffix("-") { out.removeLast() }
        return String(out.prefix(max))
    }
}
