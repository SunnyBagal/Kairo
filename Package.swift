// swift-tools-version: 6.0
// Owner: Artu 1. See CONTRACTS.md section 1.
import PackageDescription

let package = Package(
    name: "AgentPet",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "PetCore", targets: ["PetCore"]),
        .executable(name: "PetApp", targets: ["PetApp"]),
        .executable(name: "pet", targets: ["pet"]),
    ],
    targets: [
        .target(name: "PetCore"),
        .executableTarget(name: "PetApp", dependencies: ["PetCore"], resources: [.copy("Resources")]),
        .executableTarget(name: "pet", dependencies: ["PetCore"]),
        .testTarget(name: "PetCoreTests", dependencies: ["PetCore"], resources: [.copy("Fixtures")]),
    ]
)
