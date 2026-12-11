import Foundation

/// ~/Documents/Earshot/Vocabulary.txt, editable by the user.
/// - A plain line is a term or name your calls use ("roadmap", "Maya"): the notes model uses them to fix misheard words.
/// - "heard -> meant" fixes a word the engine keeps getting wrong, in every new transcript.
/// - Lines starting with # are comments.
enum Vocabulary {
    static var url: URL { Paths.root.appendingPathComponent("Vocabulary.txt") }

    struct Loaded { var terms: [String]; var fixes: [(heard: String, meant: String)] }

    static func load() -> Loaded {
        ensureFile()
        let text = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        var terms: [String] = [], fixes: [(String, String)] = []
        for raw in text.split(separator: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            if let r = line.range(of: "->") {
                let heard = line[..<r.lowerBound].trimmingCharacters(in: .whitespaces)
                let meant = line[r.upperBound...].trimmingCharacters(in: .whitespaces)
                if !heard.isEmpty && !meant.isEmpty { fixes.append((heard, meant)); terms.append(meant) }
            } else {
                terms.append(line)
            }
        }
        var seen = Set<String>()
        return Loaded(terms: terms.filter { seen.insert($0.lowercased()).inserted }, fixes: fixes)
    }

    /// Applies "heard -> meant" fixes as whole-word, case-insensitive replacements.
    static func applyFixes(_ text: String, _ fixes: [(heard: String, meant: String)]) -> String {
        var t = text
        for f in fixes {
            let pattern = "\\b" + NSRegularExpression.escapedPattern(for: f.heard) + "\\b"
            guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { continue }
            t = re.stringByReplacingMatches(in: t, range: NSRange(t.startIndex..., in: t),
                                            withTemplate: NSRegularExpression.escapedTemplate(for: f.meant))
        }
        return t
    }

    static func ensureFile() {
        guard !FileManager.default.fileExists(atPath: url.path) else { return }
        Paths.ensure()
        try? defaultText.write(to: url, atomically: true, encoding: .utf8)
    }

    static let defaultText = """
    # Earshot vocabulary
    # One term or name per line: the notes model uses these to fix misheard words in the transcript and spell the notes.
    # "heard -> meant" fixes a word the engine keeps getting wrong, in every new transcript.
    # Changes apply to the next call. Lines starting with # are ignored.

    # Your company, clients, products, tools
    Earshot

    # People you meet with

    # Fixes (heard -> meant)
    """
}
