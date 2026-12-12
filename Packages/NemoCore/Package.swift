// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "NemoCore",
    platforms: [.macOS(.v14), .iOS(.v17)],
    products: [
        .library(name: "NemoCore", targets: ["NemoCore"]),
        .library(name: "NemoHermes", targets: ["NemoHermes"]),
        .library(name: "NemoAI", targets: ["NemoAI"]),
        .library(name: "NemoAgent", targets: ["NemoAgent"]),
        .library(name: "NemoMCP", targets: ["NemoMCP"]),
    ],
    targets: [
        .target(name: "NemoCore", resources: [.process("Resources")]),
        .target(name: "NemoHermes", dependencies: ["NemoCore"]),
        .target(name: "NemoAI", dependencies: ["NemoCore"]),
        .target(name: "NemoAgent", dependencies: ["NemoAI", "NemoCore"]),
        .target(name: "NemoMCP", dependencies: ["NemoAgent", "NemoAI", "NemoCore"]),
        .testTarget(name: "NemoCoreTests", dependencies: ["NemoCore"]),
        .testTarget(name: "NemoHermesTests", dependencies: ["NemoHermes"], resources: [.process("Fixtures")]),
        // Test-only executable (no product): Swift client for integrations/hermes-nemo/verify_swift_e2e.py.
        .executableTarget(name: "NemoHermesE2EClient", dependencies: ["NemoHermes", "NemoCore"], path: "Tests/NemoHermesE2EClient"),
        .testTarget(name: "NemoAITests", dependencies: ["NemoAI"]),
        .testTarget(name: "NemoAgentTests", dependencies: ["NemoAgent"]),
        .testTarget(name: "NemoMCPTests", dependencies: ["NemoMCP"]),
    ]
)
