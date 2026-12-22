import AppKit
import Combine
import UserNotifications

struct UpdateOffer: Equatable {
    let revision: String
    let build: Int
    let version: String
    let summary: String

    init?(_ text: String, installed: Int) {
        let lines = text.components(separatedBy: "\n")
        guard lines.count >= 4, lines[0].count == 40, lines[0].allSatisfy(\.isHexDigit),
              let number = Int(lines[1]), number > installed, !lines[2].isEmpty else { return nil }
        revision = lines[0]
        build = number
        version = lines[2]
        summary = lines[3]
    }

    static func canInstall(recording: Bool, processing: Bool, calling: Bool) -> Bool {
        !recording && !processing && !calling
    }
}

/// Only the recorder owns this state. A one-shot launchd job builds and
/// replaces the bundle so a quit during compilation cannot interrupt it.
final class Updates: ObservableObject {
    static let shared = Updates()
    static let build = Int(Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "") ?? 0
    static let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
    // The previous build can still be confirming this launch. Keep its worker and its
    // state files separate so the first public check cannot interrupt it.
    private let directory = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/Earshot/Updates/graymade")
    private var job: String { (Bundle.main.bundleIdentifier ?? "Earshot") + ".updater.graymade" }
    @Published private(set) var offer: UpdateOffer?
    @Published private(set) var state = ""
    @Published private(set) var waiting = false

    var working: Bool { ["checking", "building", "verifying", "ready", "installing"].contains(state) }
    var needsIdle: Bool { waiting || state == "ready" }

    var message: String {
        if waiting || state == "ready" { return "Earshot will install when calls, recording and notes have finished." }
        switch state {
        case "checking": return "Checking for updates…"
        case "current": return "Earshot is up to date."
        case "unavailable": return "Earshot can’t reach the update site right now."
        case "tools": return "Install or update Apple’s Command Line Tools to get Swift 6.2 or later."
        case "space": return "Free up at least 3 GB of disk space and try again."
        case "source", "history": return "The update source or its history changed unexpectedly. Use the manual update instructions."
        case "signature": return "The signing certificate changed. Earshot kept your current version."
        case "failed": return "Earshot couldn’t build or install the update. Try again or use the manual update instructions."
        case "building": return "Building on your Mac. This can take several minutes."
        case "verifying": return "Checking the new app and its signing certificate…"
        case "installing": return "Restarting Earshot…"
        case "updated": return "Update installed."
        default: return ""
        }
    }

    /// Previous approvals and notification IDs apply only to its original source.
    static func migrateUpdateState(in defaults: UserDefaults) -> [String] {
        guard !defaults.bool(forKey: "usesGraymadeUpdates") else { return [] }
        let build = defaults.integer(forKey: "notifiedBuild")
        for key in ["queuedUpdateRevision", "installInProgress", "notifiedBuild", "lastUpdateCheck"] {
            defaults.removeObject(forKey: key)
        }
        defaults.set(true, forKey: "usesGraymadeUpdates")
        return ["update-\(build)", "update-failed"]
    }

    func start() {
        let retired = Self.migrateUpdateState(in: Settings.d)
        if !retired.isEmpty {
            UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: retired)
        }
        refresh()
        if let approved = Settings.d.string(forKey: "queuedUpdateRevision") {
            if !working, approved == offer?.revision { waiting = true }
            else { cancelWait() }
        }
        checkIfDue()
    }

    func checkIfDue() {
        guard Settings.d.object(forKey: "automaticUpdates") as? Bool ?? true,
              Date().timeIntervalSince1970 - Settings.d.double(forKey: "lastUpdateCheck") >= 86400 else { return }
        check()
    }

    func check() {
        guard !working, !waiting else { return }
        offer = nil
        Settings.d.set(Date().timeIntervalSince1970, forKey: "lastUpdateCheck")
        launch(["check", String(Self.build)], phase: "checking")
    }

    func requestInstall() {
        guard let offer, !working else { return }
        Settings.d.set(offer.revision, forKey: "queuedUpdateRevision")
        waiting = true
    }

    func cancelWait() {
        Settings.d.removeObject(forKey: "queuedUpdateRevision")
        waiting = false
    }

    func proceedWhenIdle() {
        guard waiting, let offer else { return }
        cancelWait()
        Settings.d.set(true, forKey: "installInProgress")
        launch(["install", offer.revision, String(offer.build), Bundle.main.bundlePath], phase: "building")
    }

    private func launch(_ args: [String], phase: String) {
        let plist = directory.appendingPathComponent("worker.plist")
        do {
            guard let script = Bundle.main.url(forResource: "update", withExtension: "sh") else {
                throw CocoaError(.fileNoSuchFile)
            }
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let spec: [String: Any] = [
                "Label": job, "ProgramArguments": ["/bin/bash", script.path] + args,
                "RunAtLoad": true, "LaunchOnlyOnce": true,
                "ProcessType": args.first == "install" ? "Standard" : "Background"
            ]
            try PropertyListSerialization.data(fromPropertyList: spec, format: .xml, options: 0)
                .write(to: plist, options: .atomic)
            LoginAgent.launchctl(["bootout", "\(LoginAgent.domain)/\(job)"])
            try phase.write(to: directory.appendingPathComponent("state"), atomically: true, encoding: .utf8)
            state = phase
            guard LoginAgent.launchctl(["bootstrap", LoginAgent.domain, plist.path]) == 0 else {
                throw CocoaError(.executableLoad)
            }
        } catch {
            state = "failed"
            Settings.d.removeObject(forKey: "installInProgress")
            try? state.write(to: directory.appendingPathComponent("state"), atomically: true, encoding: .utf8)
        }
    }

    /// A loaded job can still be present after its process has exited.
    private var workerRunning: Bool {
        let process = Process(), output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        process.arguments = ["print", "\(LoginAgent.domain)/\(job)"]
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return false }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return process.terminationStatus == 0 && String(decoding: data, as: UTF8.self).contains("state = running")
    }

    func refresh() {
        func read(_ name: String) -> String {
            (try? String(contentsOf: directory.appendingPathComponent(name), encoding: .utf8)) ?? ""
        }
        let result = read("state").trimmingCharacters(in: .whitespacesAndNewlines)
        if result != state { state = result }
        if working {
            // Never honor a stale handoff. A worker may also have written its
            // final result between our first read and the launchd query.
            if workerRunning { return }
            state = read("state").trimmingCharacters(in: .whitespacesAndNewlines)
            if working { state = "failed" }
        }
        if Settings.d.bool(forKey: "installInProgress") {
            Settings.d.removeObject(forKey: "installInProgress")
            if !["updated", "current", "unavailable"].contains(state) {
                notify(title: "Earshot couldn’t update", body: message, id: "update-failed")
            }
        }
        offer = ["source", "history", "unavailable"].contains(state) ? nil : UpdateOffer(read("offer"), installed: Self.build)
        guard let offer, state == "available", Settings.d.integer(forKey: "notifiedBuild") < offer.build else { return }
        Settings.d.set(offer.build, forKey: "notifiedBuild")
        notify(title: "Earshot \(offer.version) is available", body: offer.summary, id: "update-\(offer.build)")
    }

    private func notify(title: String, body: String, id: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.userInfo = ["update": true]
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
    }
}
