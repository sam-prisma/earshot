import Foundation
import Testing
@testable import Earshot

private func fixture(_ body: [(Int, String, String)]) -> String {
    "\n## Transcript\n" + body.map { "\n**\($0.1)** [\(Fmt.clock(Double($0.0)))]\n\($0.2)\n" }.joined()
}

@Test func localProof() async throws {
    let body = fixture([(0, "Alex", "We could try a new route. I will try to review the guide."),
                        (12, "Taylor", "I will ask the printer by Friday. We decided to fold the map."),
                        (50, "Alex", "I will send the file by noon.")])
    let n = try await LocalNotes.make(body, owner: "Alex", choose: { _ in [0, 8888] })
    #expect(n.decisions.count == 1 && n.next_steps.count == 2)
    #expect(n.next_steps.first?.owner == "Taylor" && n.next_steps.first?.due == "Friday")
    #expect(n.for_you.todos.first?.due == "noon")
    #expect(n.speakers.isEmpty)
    let long = Array(repeating: LocalNotes.lines(body), count: 200).flatMap { $0 }
    #expect(LocalNotes.parts(long).count > 2)
    #expect(LocalNotes.parts(long).flatMap { $0 }.count == long.count)
}

@Test func localModelExamples() async throws {
    guard ProcessInfo.processInfo.environment["EARSHOT_LOCAL_FIXTURE"] == "1" else { return }
    if let problem = LocalNotes.problem { throw NotesError(problem) }
    let short = fixture([(0,"Maya","The trail guide has six walks and a new foldout map."),
                         (12,"Alex","We decided to use recycled paper. I will send the artwork by Friday."),
                         (30,"Maya","Can the library host the launch?")])
    let none = fixture([(0,"Maya","We could run a workshop outdoors or use the reading room."),
                        (16,"Alex","Maybe the park would work. We have not decided yet.")])
    var hour = [(Int, String, String)]()
    let places = ["river path", "railway bridge", "east entrance", "nature centre", "library steps", "shaded bench"]
    for minute in 0..<60 {
        hour.append((minute * 60, "Alex", "The field guide is for visitors who have never taken this route before. The walk from the \(places[minute % 6]) is on the map. The photograph on page \(minute + 1) is already in the folder and the caption is still in review."))
        hour.append((minute * 60 + 30, "Maya", "Looking at this spread, the little marker sits close to the edge of the drawing. I can see why that label was moved. We could compare this version with the one from our last walk and ask the group for feedback."))
    }
    hour[1].2 = "We decided to use the river path for the first walk."
    hour[60].2 = "I will book the guide by Tuesday."
    hour[119].2 = "I will order the maps by Friday. Can the library host the launch?"
    for (name, body) in [("short",short), ("none",none), ("hour",fixture(hour))] {
        let start = Date()
        let n = try await LocalNotes.make(body, owner: "Alex")
        print("LOCAL \(name) parts=\(LocalNotes.parts(LocalNotes.lines(body)).count) elapsed=\(Date().timeIntervalSince(start)) \(String(decoding: try JSONEncoder().encode(n), as: UTF8.self))")
        #expect(n.decisions.count == (name == "none" ? 0 : 1))
        #expect(n.next_steps.count == (name == "none" ? 0 : name == "hour" ? 2 : 1))
        #expect(n.open_questions.count == (name == "none" ? 0 : 1))
    }
}
