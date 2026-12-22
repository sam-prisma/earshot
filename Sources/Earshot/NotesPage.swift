import AppKit
import CoreText

/// Local editable record. Kept with the transcript because the Audio folder expires.
struct NotesPage: Codable {
    var meta: SessionMeta
    var owner: String
    var notes: MeetingNotes?
    var names: [String: String]
    var model: String
    var speakers: SpeakerRecord?
    var revision: UUID?

    static func archive(_ transcript: URL) -> URL {
        transcript.deletingLastPathComponent().appendingPathComponent("." + transcript.lastPathComponent + ".json")
    }

    static func existing(_ transcript: URL) throws -> Self? {
        guard FileManager.default.fileExists(atPath: archive(transcript).path) else { return nil }
        return try load(transcript)
    }

    static func load(_ transcript: URL) throws -> Self {
        try JSONDecoder().decode(Self.self, from: Data(contentsOf: archive(transcript)))
    }

    var title: String {
        let name = meta.title ?? notes?.title ?? ""
        return name.isEmpty ? "\(meta.app) call" : name
    }

    var filename: String {
        let date = Fmt.sessionID(meta.started).prefix(10)
        let slug = Fmt.slug(title, max: 75)
        return "\(date)_\(slug.isEmpty ? "call" : slug)_\(Fmt.slug(meta.id)).md"
    }

    func save(_ transcript: URL) throws {
        try FileManager.default.createDirectory(at: Paths.notes, withIntermediateDirectories: true)
        let destination = Paths.notes.appendingPathComponent(filename)
        // A later successful retry may replace a generic, untitled placeholder.
        // Only move an unchanged generated placeholder. Keep any edits made in Finder.
        if let old = try Self.existing(transcript), old.notes == nil, old.filename != filename,
           !FileManager.default.fileExists(atPath: destination.path) {
            let placeholder = Paths.notes.appendingPathComponent(old.filename)
            if (try? String(contentsOf: placeholder, encoding: .utf8)) == old.markdown {
                try FileManager.default.moveItem(at: placeholder, to: destination)
            }
        }
        try markdown.write(to: destination, atomically: true, encoding: .utf8)
        try store(transcript)
    }

    func store(_ transcript: URL) throws {
        try JSONEncoder().encode(self).write(to: Self.archive(transcript), options: .atomic)
    }

    struct Row {
        enum Kind { case title, context, summary, heading, task, bullet, detail }
        var kind: Kind
        var text: String
        var prefix: String {
            switch kind {
            case .task: return "☐  "
            case .bullet: return "•  "
            case .detail: return "    ◦  "
            default: return ""
            }
        }
    }

    var rows: [Row] {
        let when = meta.started.formatted(date: .long, time: .shortened)
        var result = [Row(kind: .title, text: title), Row(kind: .context, text: "\(when)  ·  \(meta.app)")]
        func add(_ kind: Row.Kind, _ text: String) {
            if !text.isEmpty { result.append(Row(kind: kind, text: text)) }
        }
        guard let n = notes else {
            add(.summary, "No summary yet. Open the transcript to read the call.")
            return result
        }
        func named(_ text: String) -> String {
            names.reduce(text) { text, pair in
                text.replacingOccurrences(of: "(?<![\\w])" + NSRegularExpression.escapedPattern(for: pair.key) + "(?![\\w])",
                                          with: NSRegularExpression.escapedTemplate(for: pair.value), options: .regularExpression)
            }
        }
        let listed = (n.participants + n.speakers.map(\.label) + names.values.sorted()).map(named)
        let people = [owner] + Participants.others(listed, owner: owner)
        add(.context, people.joined(separator: ", "))
        add(.summary, named(n.summary))
        func task(_ text: String, _ due: String) -> String {
            named(text) + (due.isEmpty ? "" : " (\(due))")
        }
        let mine = n.next_steps.filter { named($0.owner).lowercased() == owner.lowercased() }
        let others = n.next_steps.filter { named($0.owner).lowercased() != owner.lowercased() }
        if !mine.isEmpty || !n.for_you.todos.isEmpty {
            add(.heading, "Your next steps")
            for step in mine { add(.task, task(step.task, step.due)) }
            if mine.isEmpty { for item in n.for_you.todos { add(.task, task(item.task, item.due)) } }
        }
        if !others.isEmpty {
            add(.heading, "Everyone else’s next steps")
            for step in others {
                let who = step.owner.isEmpty ? "Unassigned" : named(step.owner)
                add(.bullet, "\(who)  ·  " + task(step.task, step.due))
            }
        }
        for (heading, items) in [("Decisions", n.decisions), ("Open questions", n.open_questions)] where !items.isEmpty {
            add(.heading, heading)
            for item in items { add(.bullet, named(item.item)) }
        }
        for topic in n.topics {
            add(.heading, named(topic.title))
            for point in topic.points {
                add(.bullet, named(point.text))
                for detail in point.details { add(.detail, named(detail)) }
            }
        }
        return result
    }

    var markdown: String {
        rows.map { row in
            switch row.kind {
            case .title: return "# " + row.text + "\n"
            case .context: return row.text + "  "
            case .summary: return "\n" + row.text
            case .heading: return "\n## " + row.text + "\n"
            case .task: return "- [ ] " + row.text
            case .bullet: return "- " + row.text
            case .detail: return "  - " + row.text
            }
        }.joined(separator: "\n") + "\n"
    }

    var html: String {
        var out = "<meta charset=\"utf-8\">"
        var list = false
        for row in rows {
            let item = [.task, .bullet, .detail].contains(row.kind)
            if list != item { out += item ? "<ul>" : "</ul>"; list = item }
            let tag = item ? "li" : row.kind == .title ? "h1" : row.kind == .heading ? "h2" : "p"
            let escaped = row.text.replacingOccurrences(of: "&", with: "&amp;")
                .replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
            let value = item || tag == "p" ? escaped : "<strong>\(escaped)</strong>"
            out += "<\(tag)>\(value)</\(tag)>"
        }
        return out + (list ? "</ul>" : "")
    }

    var richText: NSAttributedString {
        let text = NSMutableAttributedString()
        for row in rows {
            let heading = row.kind == .heading
            let size: CGFloat = row.kind == .title ? 23 : heading ? 15 : row.kind == .context ? 11 : 12
            let style = NSMutableParagraphStyle()
            style.lineSpacing = 2
            style.paragraphSpacing = 5
            style.paragraphSpacingBefore = heading ? 12 : 0
            style.headIndent = row.prefix.isEmpty ? 0 : 15
            let font = NSFont.systemFont(ofSize: size, weight: heading || row.kind == .title ? .semibold : .regular)
            text.append(NSAttributedString(string: row.prefix + row.text + "\n", attributes: [.font: font, .paragraphStyle: style]))
        }
        return text
    }

    func copy() {
        let pasteboard = NSPasteboard.general
        let text = richText
        pasteboard.clearContents()
        pasteboard.setString(text.string, forType: .string)
        pasteboard.setString(html, forType: .html)
        if let rtf = text.rtf(from: NSRange(location: 0, length: text.length)) { pasteboard.setData(rtf, forType: .rtf) }
    }

    func pdf() throws -> Data {
        let data = NSMutableData()
        var page = CGRect(x: 0, y: 0, width: 612, height: 792)
        guard let consumer = CGDataConsumer(data: data),
              let context = CGContext(consumer: consumer, mediaBox: &page, nil) else { throw NotesError("Couldn’t create a PDF.") }
        let path = CGPath(rect: page.insetBy(dx: 52, dy: 52), transform: nil)
        let text = richText
        let framesetter = CTFramesetterCreateWithAttributedString(text)
        var index = 0
        while index < text.length {
            let frame = CTFramesetterCreateFrame(framesetter, CFRange(location: index, length: 0), path, nil)
            let count = CTFrameGetVisibleStringRange(frame).length
            guard count > 0 else { throw NotesError("Couldn’t fit this page.") }
            context.beginPDFPage(nil)
            context.textMatrix = .identity
            CTFrameDraw(frame, context)
            context.endPDFPage()
            index += count
        }
        context.closePDF()
        return data as Data
    }
}
