// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "AsrCloner",
    platforms: [
        .macOS(.v11)
    ],
    products: [
        .library(name: "AsrClonerCore", targets: ["AsrClonerCore"]),
        .executable(name: "asrcloner", targets: ["AsrClonerCLI"]),
        .executable(name: "AsrClonerApp", targets: ["AsrClonerApp"])
    ],
    targets: [
        .target(
            name: "AsrClonerCore",
            path: "Sources/AsrClonerCore"
        ),
        .executableTarget(
            name: "AsrClonerCLI",
            dependencies: ["AsrClonerCore"],
            path: "Sources/AsrClonerCLI"
        ),
        .executableTarget(
            name: "AsrClonerApp",
            dependencies: ["AsrClonerCore"],
            path: "Sources/AsrClonerApp"
        ),
        .testTarget(
            name: "AsrClonerCoreTests",
            dependencies: ["AsrClonerCore"],
            path: "Tests/AsrClonerCoreTests"
        )
    ]
)
