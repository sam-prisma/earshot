import Foundation
import Testing
@testable import Earshot

@Test func loginLocation() throws {
    let fm = FileManager.default
    let id = "local.loginprobe." + UUID().uuidString
    let root = fm.temporaryDirectory.appendingPathComponent(id)
    defer { try? fm.removeItem(at: root) }

    func fixture(_ folder: String) throws -> Bundle {
        let app = root.appendingPathComponent(folder + "/Probe.app")
        let macOS = app.appendingPathComponent("Contents/MacOS")
        try fm.createDirectory(at: macOS, withIntermediateDirectories: true)
        let info = ["CFBundleIdentifier": id, "CFBundleExecutable": "Probe", "CFBundlePackageType": "APPL"]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            .write(to: app.appendingPathComponent("Contents/Info.plist"))
        try fm.copyItem(at: URL(fileURLWithPath: "/usr/bin/true"), to: macOS.appendingPathComponent("Probe"))
        return try #require(Bundle(url: app))
    }
    let built = try fixture("build")
    let installed = try fixture("Applications")
    let user = try fixture("Home/Applications")
    let moved = try fixture("Relocated")
    func selected(_ current: Bundle, registered: Bundle?) throws -> String {
        let data = try registered.map { app in
            try PropertyListSerialization.data(fromPropertyList: ["ProgramArguments": [try #require(app.executablePath)]],
                                               format: .xml, options: 0)
        }
        return LoginAgent.preferredBundle(current: current, installed: [installed.bundleURL, user.bundleURL], registration: data).bundlePath
    }

    #expect(try selected(built, registered: nil) == installed.bundlePath)
    #expect(try selected(built, registered: installed) == installed.bundlePath)
    #expect(try selected(built, registered: built) == installed.bundlePath)
    try fm.removeItem(at: installed.bundleURL)
    #expect(try selected(built, registered: installed) == user.bundlePath)
    try fm.removeItem(at: user.bundleURL)
    #expect(try selected(moved, registered: installed) == moved.bundlePath)
    #expect(try selected(built, registered: moved) == moved.bundlePath)
    try fm.removeItem(at: moved.bundleURL)
    #expect(try selected(built, registered: moved) == built.bundlePath)
    print("PASS installed copy wins, stale build repaired, move followed, surviving registration preserved, missing path repaired")
}
