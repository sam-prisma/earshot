import Foundation

/// ~/Documents/Earshot/Profile.txt: who the notes are for.
/// "Name:" is how your microphone is labelled in transcripts and notes. "About:" (any number of lines after it)
/// is optional context for the notes model: your role, company, clients, projects, words you use.
enum Profile {
    static var url: URL { Paths.root.appendingPathComponent("Profile.txt") }

    struct Loaded { var name: String; var about: String }

    static func load() -> Loaded {
        ensureFile()
        let text = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        var name = "", about: [String] = [], inAbout = false
        for raw in text.components(separatedBy: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("#") { continue }
            if !inAbout, line.lowercased().hasPrefix("name:") {
                name = String(line.dropFirst(5)).trimmingCharacters(in: .whitespaces)
            } else if line.lowercased().hasPrefix("about:") {
                inAbout = true
                let rest = String(line.dropFirst(6)).trimmingCharacters(in: .whitespaces)
                if !rest.isEmpty { about.append(rest) }
            } else if inAbout {
                about.append(raw)
            }
        }
        if name.isEmpty { name = defaultName }
        // The name becomes a Markdown speaker label: keep it to one plain line.
        name = Notes.clean(name, max: 40)
        if name.isEmpty { name = "Me" }
        return Loaded(name: name, about: about.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines))
    }

    static var defaultName: String {
        NSFullUserName().split(separator: " ").first.map(String.init) ?? "Me"
    }

    static func ensureFile() {
        guard !FileManager.default.fileExists(atPath: url.path) else { return }
        Paths.ensure()
        let text = """
        # Earshot profile: the notes model reads this to know who the notes are for.
        # Name is how your microphone is labelled in transcripts and notes.
        # About is optional: your role, company, clients, projects, anything that helps the notes make sense.
        # Lines starting with # are ignored. Changes apply to the next call (or Redo Notes).

        Name: \(defaultName)

        About:

        """
        try? text.write(to: url, atomically: true, encoding: .utf8)
    }
}

extension Profile {
    /// Writes the name and about text back, keeping the file readable by hand.
    static func save(name: String, about: String) {
        Paths.ensure()
        let n = Notes.clean(name, max: 40)
        let text = """
        # Earshot profile: the notes model reads this to know who the notes are for.
        # Name is how your microphone is labelled in transcripts and notes.
        # About is optional: your role, company, clients, projects, anything that helps the notes make sense.
        # Lines starting with # are ignored. Changes apply to the next call (or Redo Notes).

        Name: \(n.isEmpty ? defaultName : n)

        About:
        \(about.trimmingCharacters(in: .whitespacesAndNewlines))

        """
        try? text.write(to: url, atomically: true, encoding: .utf8)
    }
}
