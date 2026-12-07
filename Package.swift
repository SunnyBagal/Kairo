// swift-tools-version: 6.0
// See CONTRACTS.md section 1. v0.1.2: renamed from AgentPet to Kairo (section 13).
import PackageDescription

let package = Package(
    name: "Kairo",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "KairoCore", targets: ["KairoCore"]),
        .executable(name: "KairoApp", targets: ["KairoApp"]),
        .executable(name: "kairo", targets: ["kairo"]),
    ],
    targets: [
        .target(name: "KairoCore"),
        .executableTarget(name: "KairoApp", dependencies: ["KairoCore"], resources: [.copy("Resources")]),
        .executableTarget(name: "kairo", dependencies: ["KairoCore"]),
        .testTarget(name: "KairoCoreTests", dependencies: ["KairoCore"], resources: [.copy("Fixtures")]),
        // v1.4: panel model tests against real KairoCore readings (requested by Codex and Bunny in HANDOFF).
        .testTarget(name: "KairoAppTests", dependencies: ["KairoApp", "KairoCore"]),
    ]
)
