import Testing
@testable import Earshot

@Test func updates() {
    let hash = String(repeating: "a", count: 40)
    let text = "\(hash)\n9\n0.9.1\nA small improvement."
    #expect(UpdateOffer(text, installed: 8)?.revision == hash)
    #expect(UpdateOffer(text, installed: 9) == nil)
    #expect(UpdateOffer(text, installed: 10) == nil)
    #expect(UpdateOffer("bad\n10\n1.0\n", installed: 8) == nil)
    #expect(UpdateOffer.canInstall(recording: false, processing: false, calling: false))
    #expect(!UpdateOffer.canInstall(recording: true, processing: false, calling: false))
    #expect(!UpdateOffer.canInstall(recording: false, processing: true, calling: false))
    #expect(!UpdateOffer.canInstall(recording: false, processing: false, calling: true))
    print("PASS higher build only, invalid offer, recording, processing and live call refused")
}
