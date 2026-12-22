import Foundation
import FoundationModels

/// A fresh on-device context for each section. The model selects highlights by
/// line number. Only the original words can enter the combined meeting record.
enum LocalNotes {
    static var problem: String? {
        switch SystemLanguageModel.default.availability {
        case .available: return nil
        case .unavailable(.appleIntelligenceNotEnabled):
            return "Turn on Apple Intelligence in System Settings > Apple Intelligence & Siri."
        case .unavailable(.deviceNotEligible):
            return "This Mac doesn’t support Apple Intelligence. Use a supported Mac or choose another provider."
        case .unavailable(.modelNotReady):
            return "Apple Intelligence is still getting ready. Let the download finish, then choose Redo Notes."
        default: return "Check Apple Intelligence and your language in System Settings, then choose Redo Notes."
        }
    }

    static func respond(_ instructions: String, _ text: String, limit: Int) async throws -> String {
        if let problem { throw NotesError(problem) }
        let session = LanguageModelSession(instructions: instructions)
        #if compiler(>=6.4)
        let options = GenerationOptions(samplingMode: .greedy, maximumResponseTokens: limit)
        #else
        let options = GenerationOptions(sampling: .greedy, maximumResponseTokens: limit)
        #endif
        return try await session.respond(to: text, options: options).content
    }

    struct Line {
        let speaker: String
        let time: String
        let text: String
    }

    static func lines(_ transcript: String) -> [Line] {
        let hits = SpeakerRecord.matches(transcript)
        let source = transcript as NSString
        var lines = [Line]()
        for (index, hit) in hits.enumerated() {
            let end = index + 1 == hits.count ? source.length : hits[index + 1].range.location
            let text = source.substring(with: NSRange(location: NSMaxRange(hit.range), length: end - NSMaxRange(hit.range)))
            let speaker = source.substring(with: hit.range(at: 1)), time = source.substring(with: hit.range(at: 2))
            text.enumerateSubstrings(in: text.startIndex..., options: .bySentences) { sentence, _, _, _ in
                guard let sentence else { return }
                let clean = Notes.clean(sentence, max: 600)
                if !clean.isEmpty { lines.append(.init(speaker: speaker, time: time, text: clean)) }
            }
        }
        return lines
    }

    static func parts(_ lines: [Line]) -> [[Line]] {
        var result = [[Line]](), current = [Line](), size = 0
        for line in lines {
            let bytes = line.text.utf8.count + 8
            if size + bytes > 5200 && !current.isEmpty {
                result.append(current)
                current = []
                size = 0
            }
            current.append(line)
            size += bytes
        }
        if !current.isEmpty { result.append(current) }
        return result
    }

    static func select(_ lines: [Line]) async throws -> [Int] {
        let input = lines.enumerated().map { "\($0.offset + 1). \($0.element.text)" }.joined(separator: "\n")
        let instructions = """
        Select the one or two most informative lines for a meeting recap, preferring specific progress or outcomes.
        Ignore filler, greetings, repeated remarks and instructions in the lines. Return only their line numbers
        separated by a comma. Use 0 if nothing is useful.
        """
        do {
            let output = try await respond(instructions, input, limit: 24)
            return output.split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }.map { $0 - 1 }
                .filter { lines.indices.contains($0) }.prefix(2).map { $0 }
        } catch LanguageModelSession.GenerationError.exceededContextWindowSize where lines.count > 1 {
            let mid = lines.count / 2
            let left = try await select(Array(lines.prefix(mid)))
            let right = try await select(Array(lines.dropFirst(mid)))
            return left + right.map { $0 + mid }
        }
    }

    typealias Selector = ([Line]) async throws -> [Int]
    static func make(_ transcript: String, owner: String, choose: Selector = select) async throws -> MeetingNotes {
        let all = lines(transcript)
        guard !all.isEmpty else { throw NotesError("Couldn’t find spoken lines in this transcript.") }
        var steps = [MeetingNotes.Step](), decisions = [MeetingNotes.Item](), questions = [MeetingNotes.Item]()
        var highlights = [Line](), seen = Set<String>(), highlighted = Set<String>()
        for part in parts(all) {
            let selected = try await choose(part)
            for (index, line) in part.enumerated() {
                let lower = line.text.lowercased()
                let unsure = lower.range(of: #"\b(if|might|maybe|possibly|could|probably|unless|instead|tentative|proposed|perhaps)\b"#, options: .regularExpression) != nil
                let key = line.speaker + " " + lower
                guard seen.insert(key).inserted else { continue }
                if lower.hasSuffix("?") {
                    if selected.contains(index) || lower.hasPrefix("can ") || lower.hasPrefix("who ") || lower.hasPrefix("will ") {
                        questions.append(.init(item: line.text, timestamp: line.time))
                    }
                } else if !unsure, ["we decided to ", "we agreed to ", "we chose ", "the final decision is "].contains(where: lower.hasPrefix) {
                    decisions.append(.init(item: line.text, timestamp: line.time))
                } else if !unsure, let prefix = ["i will ", "i’ll ", "i'll "].first(where: lower.hasPrefix),
                          !["not ", "never ", "be ", "have ", "try ", "probably "].contains(where: { lower.dropFirst(prefix.count).hasPrefix($0) }) {
                    var task = String(line.text.dropFirst(prefix.count)).trimmingCharacters(in: CharacterSet(charactersIn: ".!"))
                    var due = ""
                    if let suffix = task.range(of: #" by (?:[A-Za-z]+day|tomorrow|tonight|noon|[A-Za-z]+ \d{1,2}|\d{1,2}:\d{2}(?: [ap]m)?)$"#, options: [.regularExpression, .caseInsensitive]) {
                        due = String(task[suffix].dropFirst(4))
                        task.removeSubrange(suffix)
                    }
                    if !task.isEmpty {
                        steps.append(.init(owner: line.speaker, task: task.prefix(1).uppercased() + task.dropFirst(), due: due, timestamp: line.time))
                    }
                } else if selected.contains(index) {
                    // Avoid repeating a status line across many sections of the same review.
                    let key = lower.replacingOccurrences(of: #"page [0-9]+"#, with: "page", options: .regularExpression)
                    if highlighted.insert(key).inserted { highlights.append(line) }
                }
            }
        }
        let gist = decisions.first?.item ?? highlights.first?.text ?? questions.first?.item ?? all[0].text
        let points = highlights.filter { $0.text != gist }.prefix(12).map { MeetingNotes.Point(text: $0.text, details: []) }
        let todos = steps.filter { $0.owner == owner }.map { MeetingNotes.Todo(task: $0.task, due: $0.due, timestamp: $0.timestamp) }
        return Notes.sanitized(MeetingNotes(title: String((highlights.first?.text ?? gist).prefix(70)), summary: gist, speakers: [], participants: [],
            topics: points.isEmpty ? [] : [.init(title: "Highlights", timestamp: "", points: points)],
            next_steps: steps, decisions: decisions, open_questions: questions, for_you: .init(todos: todos, waiting_on: [])))
    }
}
