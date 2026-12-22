import Foundation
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

@Test func publicUpdateMigration() throws {
    let suite = "UpdateTests." + UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    defaults.set(true, forKey: "usesPublicUpdates")
    defaults.set(false, forKey: "automaticUpdates")
    defaults.set(99, forKey: "notifiedBuild")
    defaults.set("previous", forKey: "queuedUpdateRevision")
    defaults.set(true, forKey: "installInProgress")
    defaults.set(123, forKey: "lastUpdateCheck")
    #expect(Updates.migrateUpdateState(in: defaults) == ["update-99", "update-failed"])
    #expect(defaults.object(forKey: "automaticUpdates") as? Bool == false)
    for key in ["notifiedBuild", "queuedUpdateRevision", "installInProgress", "lastUpdateCheck"] {
        #expect(defaults.object(forKey: key) == nil)
    }
    defaults.set("public", forKey: "queuedUpdateRevision")
    #expect(Updates.migrateUpdateState(in: defaults).isEmpty)
    #expect(defaults.string(forKey: "queuedUpdateRevision") == "public")

    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()
    let fixture = Process()
    fixture.executableURL = URL(fileURLWithPath: "/bin/bash")
    fixture.arguments = [root.appendingPathComponent("scripts/test-public-updates.sh").path]
    try fixture.run()
    fixture.waitUntilExit()
    #expect(fixture.terminationStatus == 0)
}

@Test func signedUpdateInstall() throws {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()
    let fixture = Process()
    fixture.executableURL = URL(fileURLWithPath: "/bin/bash")
    fixture.arguments = [root.appendingPathComponent("scripts/test-signed-update.sh").path]
    try fixture.run()
    fixture.waitUntilExit()
    #expect(fixture.terminationStatus == 0)
}
