// swift-tools-version: 6.4
import PackageDescription

let package = Package(
    name: "siri-cli",
    platforms: [.macOS("27.0")],
    targets: [
        .target(name: "SiriCore"),
        .executableTarget(name: "siri", dependencies: ["SiriCore"]),
        .executableTarget(name: "siri-eval", dependencies: ["SiriCore"]),
        .testTarget(name: "SiriCoreTests", dependencies: ["SiriCore"]),
    ]
)
