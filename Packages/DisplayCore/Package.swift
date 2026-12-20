// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "DisplayCore",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "DisplayCore", targets: ["DisplayCore"]),
        .executable(name: "mbd-probe", targets: ["mbd-probe"]),
    ],
    targets: [
        .target(name: "DisplayCore"),
        .executableTarget(name: "mbd-probe", dependencies: ["DisplayCore"]),
        .testTarget(name: "DisplayCoreTests", dependencies: ["DisplayCore"],
                    resources: [.copy("Fixtures")]),
    ]
)
