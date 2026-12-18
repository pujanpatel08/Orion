// swift-tools-version: 6.2
// Throwaway M0 voice benchmark.
// FluidAudio is pinned to release tag v0.18.7 (commit a4a2679), checked out into
// vendor/FluidAudio by ./fetch_fluidaudio.sh, which verifies the commit and removes the
// one optional prebuilt binary target (NeMo text normalization) so SwiftPM never fetches
// it. Only the "TTS" trait is enabled (no diarizer, no NeMo normalizer).
// With the owner's OK to fetch that xcframework, the equivalent URL pin is:
//   .package(url: "https://github.com/FluidInference/FluidAudio", exact: "0.18.7", traits: ["TTS"])
import PackageDescription

let package = Package(
    name: "voicebench",
    platforms: [.macOS(.v15)],
    dependencies: [
        .package(path: "vendor/FluidAudio", traits: ["TTS"])
    ],
    targets: [
        .executableTarget(
            name: "voicebench",
            dependencies: [.product(name: "FluidAudio", package: "FluidAudio")],
            swiftSettings: [.swiftLanguageMode(.v5)]
        )
    ]
)
