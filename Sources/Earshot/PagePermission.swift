import CryptoKit
import Foundation

/// Approve only the precise page we composed, before the connector acts.
/// The hook receives the proposed tool input on stdin. The one-use ticket
/// contains only a digest. No names, notes or tool input go on the command line.
struct PagePermission {
    let id: UUID
    let ticket: URL

    init(directory: URL, id: UUID = UUID()) {
        self.id = id
        ticket = directory.appendingPathComponent("page-" + id.uuidString)
    }

    static func digest(_ input: [String: Any]) throws -> Data {
        let data = try JSONSerialization.data(withJSONObject: input, options: [.sortedKeys])
        return Data(SHA256.hash(data: data))
    }

    func prepare(expected: [String: Any], executable: String) throws -> String {
        let quoted = "'" + executable.replacingOccurrences(of: "'", with: "'\\''") + "'"
        let command = quoted + " --authorize-page " + id.uuidString
        let settings = ["hooks": ["PreToolUse": [["hooks": [["type": "command", "command": command]]]]]]
        let data = try JSONSerialization.data(withJSONObject: settings)
        try Self.digest(expected).write(to: ticket, options: .withoutOverwriting)
        return String(decoding: data, as: UTF8.self)
    }

    func consume(_ event: Data) -> Bool {
        guard let object = try? JSONSerialization.jsonObject(with: event) as? [String: Any],
              object["hook_event_name"] as? String == "PreToolUse",
              object["tool_name"] as? String == NotesDoc.batchTool,
              let input = object["tool_input"] as? [String: Any],
              let proposed = try? Self.digest(input),
              let expected = try? Data(contentsOf: ticket), proposed == expected else { return false }
        // Parallel identical calls can both read the ticket, only one can remove it.
        return unlink(ticket.path) == 0
    }

    static func respond(_ arguments: [String]) -> Never {
        guard arguments.count == 3, let id = UUID(uuidString: arguments[2]),
              PagePermission(directory: CLI.workDir, id: id).consume(FileHandle.standardInput.readDataToEndOfFile())
        else { exit(2) }
        print(#"{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"allow"}}"#)
        exit(0)
    }
}
