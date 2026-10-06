// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "QuickRate",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "QuickRateCore"),
        .executableTarget(name: "QuickRate", dependencies: ["QuickRateCore"]),
        .testTarget(name: "QuickRateCoreTests", dependencies: ["QuickRateCore"]),
    ],
    swiftLanguageModes: [.v5]
)
