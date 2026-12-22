import Foundation
import Testing
@testable import Earshot

@Test func followUpUsesTeamFactsOnly() async throws {
    var page = samplePage()
    page.names["Speaker 1"] = "Quinn"
    page.notes?.summary = "Private aside"
    page.notes?.for_you.todos[0].task = "Personal reminder"
    let result = try await FollowUp.draft(page) { instructions, facts, schema in
        #expect(instructions.contains("No heading"))
        #expect(schema.contains("message"))
        #expect(facts.contains("Owner: Quinn | Due: Friday"))
        #expect(facts.contains("foldout map") && facts.contains("library"))
        #expect(!facts.contains("Personal reminder") && !facts.contains("Private aside"))
        #expect(!facts.contains("Maya Chen") && !facts.contains("Speaker 1"))
        return Data(#"{"message":"Thanks everyone. Quinn will confirm the print date by Friday."}"#.utf8)
    }
    #expect(result.hasPrefix("Thanks everyone"))
    page.notes?.decisions = []
    page.notes?.next_steps = []
    page.notes?.open_questions = []
    #expect(throws: NotesError.self) { try FollowUp.facts(page) }
}
