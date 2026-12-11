import AVFoundation
import Foundation
import Speech

/// Asks for every permission in one pass so the user clicks Allow once, up front.
enum Permissions {
    @discardableResult
    static func requestAll() async -> [String] {
        var report: [String] = []
        Paths.ensure()   // first write into ~/Documents triggers the Documents prompt
        report.append("documents folder: \(FileManager.default.isWritableFile(atPath: Paths.root.path) ? "ok" : "NOT writable")")

        let mic = await AVCaptureDevice.requestAccess(for: .audio)
        report.append("microphone: \(mic ? "allowed" : "DENIED")")

        let speech: SFSpeechRecognizerAuthorizationStatus = await withCheckedContinuation { c in
            SFSpeechRecognizer.requestAuthorization { c.resume(returning: $0) }
        }
        report.append("speech recognition: \(speech == .authorized ? "allowed" : "status \(speech.rawValue)")")

        // Starting a tap shows the "System Audio Recording" prompt the first time.
        let probe = SystemAudioCapture { _, _ in }
        do {
            try probe.start()
            try? await Task.sleep(for: .seconds(1.5))
            probe.stop()
            report.append("call audio tap: started (\(probe.callbacks) callbacks)")
        } catch {
            report.append("call audio tap: FAILED \(error.localizedDescription)")
        }

        let tabs = await MainActor.run { BrowserTabs.chromeTabs() }
        report.append("chrome tab titles: \(tabs.isEmpty ? "none read (Chrome closed or not allowed)" : "ok, \(tabs.count) tabs")")

        if !Participants.trusted { await MainActor.run { Participants.requestAccess() } }
        report.append("participant names (Accessibility): \(Participants.trusted ? "allowed" : "not allowed yet, see System Settings > Privacy & Security > Accessibility")")

        do {
            try await Transcriber.ensureAssets()
            report.append("speech model: installed")
            if Transcriber.engine == "parakeet" {
                _ = try await Parakeet.shared.prepare()
                report.append("Parakeet speech model: ready")
            }
        } catch {
            report.append("speech model: FAILED \(error.localizedDescription)")
        }
        do {
            try await Diarizer.prepare()
            report.append("speaker separation models: ready")
        } catch {
            report.append("speaker separation models: FAILED \(error.localizedDescription) (transcripts fall back to one Them speaker)")
        }
        let notes = NotesProvider.current
        report.append("notes: \(notes.modelLabel)\(notes.problem.map { ", NOT READY: \($0)" } ?? ", ready")")
        for line in report { Log.info("permissions: \(line)") }
        return report
    }
}
