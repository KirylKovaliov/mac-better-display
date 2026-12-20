// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "MacBetterDisplay",
    platforms: [.macOS(.v15)],
    targets: [
        .executableTarget(
            name: "MacBetterDisplay",
            path: "Sources/MacBetterDisplay"
        ),
    ]
)
