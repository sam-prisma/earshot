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
        .executableTarget(
            name: "Earshot",
            dependencies: [.product(name: "FluidAudio", package: "FluidAudio")],
            path: "Sources/Earshot",
            swiftSettings: [.swiftLanguageMode(.v5)],
            linkerSettings: [
                .linkedFramework("CoreAudio"),
                .linkedFramework("AVFAudio"),
                .linkedFramework("Speech"),
                .linkedFramework("ServiceManagement"),
                .linkedFramework("UserNotifications"),
                .linkedFramework("ApplicationServices"),
            ]
        )
    ]
)
