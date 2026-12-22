import AppKit
import SwiftUI

enum RecordingMode: String, CaseIterable {
    case ask, always, manual
    var title: String {
        switch self {
        case .ask: return "Ask me each time"
        case .always: return "Record every call"
        case .manual: return "Only when I press record"
        }
    }

    static func migrate(_ defaults: UserDefaults) {
        guard defaults.string(forKey: "recordingMode") == nil else { return }
        let old = defaults.object(forKey: "autoRecord") as? Bool
        let mode: Self = old.map { $0 ? .always : .manual } ?? (defaults.bool(forKey: "onboarded") ? .always : .ask)
        defaults.set(mode.rawValue, forKey: "recordingMode")
    }

    @MainActor static func choose() {
        let alert = NSAlert()
        alert.messageText = "When should Earshot record?"
        alert.informativeText = "Tell everyone before recording. Muting yourself in the call still lets Earshot hear you and the room. You can change this in Settings."
        for mode in allCases { alert.addButton(withTitle: mode.title) }
        NSApp.activate()
        let index = alert.runModal().rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
        Settings.mode = allCases.indices.contains(index) ? allCases[index] : .ask
    }
}

struct JoinGate {
    enum Action { case wait, ask, record }
    private var first: Date?
    private var last: Date?
    private var answered = false
    var inGrace: Bool { last != nil && !answered }
    mutating func dismiss() { answered = true }

    mutating func step(_ now: Date, live: Bool, mode: RecordingMode, hold: Double, grace: Double,
                       lastScanFoundCall: Bool = false) -> Action {
        if answered && lastScanFoundCall { last = now; return .wait }
        if let last, now.timeIntervalSince(last) >= grace { self = Self() }
        guard live else {
            first = nil
            if last == nil { self = Self() }
            return .wait
        }
        last = now
        if first == nil { first = now }
        guard !answered, mode != .manual, now.timeIntervalSince(first!) >= hold else { return .wait }
        return mode == .ask ? .ask : .record
    }
}

struct PromptView: View {
    let icon: NSImage
    let question: String
    let detail: String
    let yes: String
    let no: String
    let answer: (Bool) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 17) {
            HStack(spacing: 12) {
                Image(nsImage: icon).resizable().frame(width: 44, height: 44).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(question).font(.system(size: 16, weight: .semibold))
                    Text(detail).foregroundStyle(.secondary).font(.callout)
                }.fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 10) {
                Spacer()
                Button(no) { answer(false) }.keyboardShortcut(.cancelAction)
                Button(yes) { answer(true) }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
            }.controlSize(.large)
        }
        .padding(18).frame(width: 380)
        .background(Color(nsColor: .windowBackgroundColor))
    }
}

final class CallPrompt {
    private var panel: NSPanel?
    private(set) var question: String?

    func hide() {
        panel?.orderOut(nil)
        panel = nil
        question = nil
    }

    func show(at anchor: NSStatusBarButton?, question: String, detail: String, yes: String, no: String,
              answer: @escaping (Bool) -> Void) {
        guard self.question != question else { return }
        hide()
        let view = NSHostingView(rootView: PromptView(icon: NSApp.applicationIconImage, question: question,
                                                      detail: detail, yes: yes, no: no, answer: answer))
        let p = NSPanel(contentRect: NSRect(origin: .zero, size: view.fittingSize),
                        styleMask: [.nonactivatingPanel, .titled, .fullSizeContentView], backing: .buffered, defer: false)
        p.titleVisibility = .hidden
        p.titlebarAppearsTransparent = true
        p.title = question
        p.sharingType = .none
        p.hidesOnDeactivate = false
        p.becomesKeyOnlyIfNeeded = true
        p.level = .popUpMenu
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        p.contentView = view
        if let screen = anchor?.window?.screen ?? NSScreen.main {
            let frame = screen.visibleFrame
            let x = (anchor?.window?.frame.midX ?? frame.maxX) - p.frame.width / 2
            p.setFrameTopLeftPoint(NSPoint(x: max(frame.minX + 8, min(x, frame.maxX - p.frame.width - 8)), y: frame.maxY - 6))
        }
        self.question = question
        panel = p
        p.orderFrontRegardless()
        NSAccessibility.post(element: p, notification: .announcementRequested,
                             userInfo: [.announcement: question + " Choose in the Earshot menu.",
                                        .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }
}
