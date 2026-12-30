// swift-tools-version: 6.4
import PackageDescription

/// The rules every target is held to.
let strict: [SwiftSetting] = [
    .enableUpcomingFeature("NonisolatedNonsendingByDefault"),
    .enableUpcomingFeature("InferIsolatedConformances"),
    .enableUpcomingFeature("ExistentialAny"),
    .enableUpcomingFeature("MemberImportVisibility"),
]

let package = Package(
    name: "Tern",
    platforms: [.macOS(.v14)],
    targets: [
        // Everything that is not interface: tabs, Spaces, archive, history, search, import, and MCP on both sides.
        .target(name: "TernCore", swiftSettings: strict),
        // The app. Its code runs on the main thread unless it says otherwise.
        .executableTarget(name: "Tern", dependencies: ["TernCore"], exclude: ["Resources"], swiftSettings: strict + [.defaultIsolation(MainActor.self)]),
        // Builds, tests and releases the app: `swift run dev help`.
        .executableTarget(name: "dev", dependencies: ["TernCore", "TernTestKit"], swiftSettings: strict),
        // Plays the outside world, so that the tests need no network.
        .target(name: "TernTestKit", dependencies: ["TernCore"], path: "Tests/TernTestKit", swiftSettings: strict),
        .testTarget(name: "TernCoreTests", dependencies: ["TernCore", "TernTestKit", "dev"], swiftSettings: strict),
    ],
    swiftLanguageModes: [.v6]
)
