// swift-tools-version: 6.0
import Foundation
import PackageDescription

let packageDir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().path
let libDir = packageDir + "/Lib"

let package = Package(
    name: "QuickRate",
    platforms: [.macOS(.v14)],
    targets: [
        .target(
            name: "QuickRateCoreFFI",
            publicHeadersPath: "include",
            linkerSettings: [
                .unsafeFlags(["-L", libDir, "-lquickrate_core"]),
            ]
        ),
        .target(
            name: "QuickRateCore",
            dependencies: ["QuickRateCoreFFI"]
        ),
        .executableTarget(
            name: "QuickRate",
            dependencies: ["QuickRateCore"]
        ),
        .testTarget(
            name: "QuickRateCoreTests",
            dependencies: ["QuickRateCore"]
        ),
    ],
    swiftLanguageModes: [.v5]
)
