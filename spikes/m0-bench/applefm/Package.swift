// swift-tools-version: 6.2
// Throwaway M0 benchmark spike: Apple on-device Foundation Models (tool calling + chat latency).
import PackageDescription

let package = Package(
    name: "applefm",
    platforms: [.macOS("27.0")],
    targets: [
        .executableTarget(
            name: "afmbench",
            swiftSettings: [.defaultIsolation(MainActor.self)]
        )
    ]
)
