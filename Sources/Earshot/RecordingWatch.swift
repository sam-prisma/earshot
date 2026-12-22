import Foundation

/// A known call owns its deadline. Room noise and the global mix are useful
/// for silence reminders, but cannot extend a known call after it ends.
struct RecordingWatch {
    enum Action { case continueRecording, ask, save }
    private var evidence: Date?
    private var question: Date?
    private var snooze: Date?
    private let grace: Double
    var asking: Bool { question != nil }
    var cutoff: Date? { evidence?.addingTimeInterval(grace) }

    init(joined: Date?, grace: Double = 45) {
        evidence = joined
        self.grace = grace
    }

    mutating func keep(_ now: Date) {
        // Explicit consent to continue, including the interval spent deciding.
        evidence = nil
        snooze = now.addingTimeInterval(900)
        question = nil
    }

    mutating func step(now: Date, live: Bool, audible: Date, callerSound: Date? = nil) -> Action {
        if let last = evidence {
            evidence = live ? now : max(last, min(callerSound ?? last, now))
        }
        let ended = cutoff.map { now >= $0 } ?? false
        let recent = max(audible, callerSound ?? .distantPast)
        guard now >= (snooze ?? .distantPast), ended || now.timeIntervalSince(recent) >= 600 else {
            question = nil
            return .continueRecording
        }
        if question == nil || live { question = now }
        if !live, let question {
            if let cutoff {
                if now.timeIntervalSince(max(question, cutoff)) >= 180 { return .save }
            } else if now.timeIntervalSince(max(question, recent)) >= 180 {
                return .save
            }
        }
        return .ask
    }
}
