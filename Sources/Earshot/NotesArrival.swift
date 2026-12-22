import AppKit

enum WhenReady: String, CaseIterable {
    case claude, local, notify

    static var current: Self {
        Settings.d.string(forKey: "whenNotesReady").flatMap(Self.init(rawValue:)) ?? .notify
    }

    var label: String {
        switch self {
        case .claude: return "Open a Claude page"
        case .local: return "Open notes on this Mac"
        case .notify: return "Just notify me"
        }
    }
}

/// Only the caller stopping a new recording can enqueue an automatic opening.
/// Keep this in memory. Recovery, Redo and startup never replay browser tabs.
struct NotesArrival {
    let file: URL
    var link: String?
    var reason: String?
    let requested = Date()

    struct Queue {
        private(set) var items: [NotesArrival] = []
        var waiting: Bool { !items.isEmpty }

        mutating func add(_ item: NotesArrival) {
            guard !items.contains(where: { $0.file == item.file }) else { return }
            items.append(item)
        }

        mutating func deliver(busy: Bool, checked: Date, choice: WhenReady,
                              browse: (URL) -> Bool, local: (URL, String) -> Void) {
            guard let item = items.first, !busy, checked >= item.requested else { return }
            items.removeFirst()
            guard choice != .notify else { return }
            if choice == .claude, let link = item.link,
               NotesDoc.firstLink(in: link) == link, let url = URL(string: link) {
                if browse(url) { return }
                local(item.file, "The browser couldn’t open your Claude page. Use Copy link instead.")
            } else {
                local(item.file, item.reason ?? "")
            }
        }
    }

    @MainActor static var queue = Queue()
    @MainActor static func enqueue(_ item: NotesArrival) {
        if Paths.scratch == nil { queue.add(item) }
    }
}
