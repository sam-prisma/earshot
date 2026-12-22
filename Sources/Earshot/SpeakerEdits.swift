import Foundation

struct SpeakerEdits: Codable, Equatable {
    var names: [String: String] = [:]
    var moves: [Int: String] = [:]
}

struct SpeakerRecord: Codable {
    struct Line: Codable {
        let label: String
        let start: Double
        let end: Double
        let track: String
        var timestamp: String { Fmt.clock(start) }
    }

    var lines: [Line]
    var originalOwner: String
    var modelNotes: MeetingNotes?
    var modelNames: [String: String] = [:]
    var edits = SpeakerEdits()
    var history: [SpeakerEdits] = []

    var labels: [String] {
        var seen = Set<String>()
        return lines.map(\.label).filter { seen.insert($0).inserted }
    }

    var names: [String: String] { modelNames.merging(edits.names) { _, human in human } }
    func name(_ label: String) -> String { names[label] ?? label }
    func label(_ index: Int) -> String { edits.moves[index] ?? lines[index].label }

    static let header = try! NSRegularExpression(pattern: #"(?m)^\*\*([^*\n]+)\*\* \[(\d+:\d\d:\d\d)\]$"#)
    static func matches(_ md: String) -> [NSTextCheckingResult] {
        guard let start = md.range(of: "\n## Transcript\n")?.upperBound else { return [] }
        return header.matches(in: md, range: NSRange(start..., in: md))
    }

    /// For pre-0.10 files only. Never guess between duplicate display names.
    static func legacy(_ md: String, owner: String, names: [String: String]) -> Self {
        let lines = matches(md).map { hit -> Line in
            let name = (md as NSString).substring(with: hit.range(at: 1))
            let labels = names.filter { $0.value == name }.keys
            let start = (md as NSString).substring(with: hit.range(at: 2)).split(separator: ":")
                .reduce(0.0) { 60 * $0 + (Double($1) ?? 0) }
            return Line(label: labels.count == 1 ? labels.first! : name, start: start, end: start + 4,
                        track: name == owner ? "me" : "them")
        }
        return Self(lines: lines, originalOwner: owner, modelNames: names)
    }

    /// Preserve the user's words. Only replace headers at the stored line positions.
    func headers(_ md: String, forModel: Bool = false) throws -> String {
        let hits = Self.matches(md)
        guard hits.count == lines.count else { throw NotesError("The transcript lines changed. Reopen the original before editing speakers.") }
        let output = NSMutableString(string: md)
        for (index, hit) in hits.enumerated().reversed() {
            guard output.substring(with: hit.range(at: 2)) == lines[index].timestamp else {
                throw NotesError("The transcript times changed. Check the original before editing speakers.")
            }
            let key = label(index)
            output.replaceCharacters(in: hit.range(at: 1), with: forModel ? key : name(key))
        }
        return output as String
    }

    /// Resolve a task owner using the model's original label and, for a moved line,
    /// its source timestamp. Never undo a correction by searching rendered notes.
    func resolved() -> MeetingNotes? {
        guard var n = modelNotes else { return nil }
        var aliases = Dictionary(uniqueKeysWithValues: labels.map { ($0, name($0)) })
        for (key, guess) in modelNames { aliases[guess] = name(key) }
        let terms = aliases.keys.filter { aliases[$0] != $0 }.sorted { $0.count > $1.count }
        let pattern = terms.map(NSRegularExpression.escapedPattern).joined(separator: "|")
        let re = terms.isEmpty ? nil : try? NSRegularExpression(pattern: "(?<![\\w])(" + pattern + ")(?![\\w])")
        func resolve(_ text: String) -> String {
            guard let re else { return text }
            let result = NSMutableString(string: text)
            for hit in re.matches(in: text, range: NSRange(text.startIndex..., in: text)).reversed() {
                if let corrected = aliases[result.substring(with: hit.range)] { result.replaceCharacters(in: hit.range, with: corrected) }
            }
            return result as String
        }
        func assigned(_ person: String, at time: String) -> String {
            let hits = lines.indices.filter { lines[$0].timestamp == time &&
                [lines[$0].label, modelNames[lines[$0].label]].contains(person) }
            if hits.count == 1 { return name(label(hits[0])) }
            return aliases[person] ?? person
        }
        let owner = name(originalOwner)
        n.summary = resolve(n.summary)
        n.title = resolve(n.title)
        var seen = Set<String>()
        n.participants = (n.participants.map(resolve) + labels.map(name)).filter { seen.insert($0.lowercased()).inserted }
        n.speakers = labels.filter { $0 != originalOwner }.map {
            .init(label: $0, name: names[$0] ?? "", evidence: "")
        }
        for i in n.topics.indices {
            n.topics[i].title = resolve(n.topics[i].title)
            n.topics[i].points = n.topics[i].points.map { .init(text: resolve($0.text), details: $0.details.map(resolve)) }
        }
        for i in n.decisions.indices { n.decisions[i].item = resolve(n.decisions[i].item) }
        for i in n.open_questions.indices { n.open_questions[i].item = resolve(n.open_questions[i].item) }
        n.next_steps = n.next_steps.map {
            .init(owner: assigned($0.owner, at: $0.timestamp), task: resolve($0.task), due: $0.due, timestamp: $0.timestamp)
        }
        n.for_you.todos = n.for_you.todos.compactMap {
            guard assigned(originalOwner, at: $0.timestamp) == owner else { return nil }
            return .init(task: resolve($0.task), due: $0.due, timestamp: $0.timestamp)
        }
        n.for_you.waiting_on = n.for_you.waiting_on.compactMap {
            let who = assigned($0.who, at: $0.timestamp)
            guard who != owner else { return nil }
            return .init(who: who, item: resolve($0.item), due: $0.due, timestamp: $0.timestamp)
        }
        for step in n.next_steps where step.owner == owner && !n.for_you.todos.contains(where: { $0.task == step.task }) {
            n.for_you.todos.append(.init(task: step.task, due: step.due, timestamp: step.timestamp))
        }
        return n
    }

    func clip(for key: String, folder: URL) -> (url: URL, start: Double, length: Double)? {
        let candidates = lines.indices.filter { label($0) == key }.map { lines[$0] }
        guard let line = candidates.max(by: { $0.end - $0.start < $1.end - $1.start }),
              ["me", "them"].contains(line.track) else { return nil }
        for ext in ["m4a", "caf"] {
            let url = folder.appendingPathComponent(line.track + "." + ext)
            if FileManager.default.fileExists(atPath: url.path) {
                return (url, line.start, min(5, max(0.5, line.end - line.start)))
            }
        }
        return nil
    }
}
