// swift-tools-version:6.2
import PackageDescription

let package = Package(
    name: "Earshot",
    platforms: [.macOS("26.0")],
    dependencies: [
        // On-device speaker diarization (pyannote segmentation + WeSpeaker embeddings on Core ML), Apache-2.0.
        // Only the Diarizer trait: no TTS, no text normalization engine.
        .package(url: "https://github.com/FluidInference/FluidAudio", exact: "0.18.6", traits: ["Diarizer"]),
    ],
    targets: [
        // Echo cancelling for the mic track: WebRTC's C echo canceller from webrtc-audio-processing 0.3.1
        // (BSD-3, see Sources/CEarshotAEC/webrtc/COPYING and PATENTS) plus a small wrapper.
        .target(
            name: "CEarshotAEC",
            path: "Sources/CEarshotAEC",
            exclude: ["webrtc/COPYING", "webrtc/PATENTS"],
            cSettings: [.headerSearchPath("."), .define("WEBRTC_POSIX"), .define("WEBRTC_MAC"), .unsafeFlags(["-w"])]
        ),
        .executableTarget(
            name: "Earshot",
            dependencies: [.product(name: "FluidAudio", package: "FluidAudio"), "CEarshotAEC"],
            path: "Sources/Earshot",
            swiftSettings: [.swiftLanguageMode(.v5)],
            linkerSettings: [
                .linkedFramework("CoreAudio"),
                .linkedFramework("AVFAudio"),
                .linkedFramework("Speech"),
                .linkedFramework("ServiceManagement"),
                .linkedFramework("UserNotifications"),
                .linkedFramework("ApplicationServices"),
                .linkedFramework("Accelerate"),
            ]
        ),
        .testTarget(name: "EarshotTests", dependencies: ["Earshot"], swiftSettings: [.swiftLanguageMode(.v5)])
    ]
)
