import Testing
@testable import Earshot

@Test func ownerAliasesAndSlackControls() throws {
    let controls = ["Bold", "Emoji", "Huddles", "Saved", "Starred", "To-dos"]
    for label in controls { #expect(Participants.personName(label) == nil) }
    for ambiguous in [false, true] {
        let names = ["Jules Reed", "Maya Chen"] + (ambiguous ? ["Jules Lin"] : [])
        let roster = Dictionary(uniqueKeysWithValues: (names + controls).map { ($0, 2) })
        let choices = Participants.suggestions(roster, owner: "Jules")
        #expect(choices == (ambiguous ? ["Jules Lin", "Jules Reed", "Maya Chen"] : ["Maya Chen"]))
        var page = samplePage()
        page.owner = "Jules"
        page.names = [:]
        var n = try #require(page.notes)
        n.participants = ["Jules"] + names + controls
        n.speakers = [.init(label: "Speaker 1", name: "", evidence: "")]
        page.notes = n
        let block = Notes.render(n, owner: "Jules", names: [:], model: "Fixture")
        let doc = NotesDoc.markdown(n, meta: page.meta, owner: "Jules", names: [:]).markdown
        for text in [block, doc, page.markdown] {
            #expect(text.contains("Jules Reed") == ambiguous)
            #expect(text.contains("Jules Lin") == ambiguous)
            #expect(text.contains("Maya Chen"))
            for control in controls { #expect(!text.contains(control)) }
        }
    }
}
