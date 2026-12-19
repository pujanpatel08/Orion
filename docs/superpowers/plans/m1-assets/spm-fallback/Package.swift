// swift-tools-version: 6.2
import PackageDescription

let mainActorByDefault: [SwiftSetting] = [
    .defaultIsolation(MainActor.self),          // SE-0466
    .enableUpcomingFeature("NonisolatedNonsendingByDefault"),
    .enableUpcomingFeature("InferIsolatedConformances"),
]

let package = Package(
    name: "Orion",
    platforms: [.macOS("26.0")],
    targets: [
        .target(name: "OrionKit", swiftSettings: mainActorByDefault),
        .executableTarget(name: "Orion", dependencies: ["OrionKit"], swiftSettings: mainActorByDefault),
        .executableTarget(name: "crashprobe", dependencies: ["OrionKit"], swiftSettings: mainActorByDefault),
        .testTarget(name: "OrionKitTests", dependencies: ["OrionKit"], swiftSettings: mainActorByDefault),
    ]
)
