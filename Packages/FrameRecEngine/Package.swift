// swift-tools-version: 6.0
import PackageDescription

// The engine orchestrates a recording but never touches a platform API. Every
// effect enters through a protocol from FrameRecCore, which is why the whole
// session lifecycle can be unit tested with fakes.
let package = Package(
    name: "FrameRecEngine",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "FrameRecEngine", targets: ["FrameRecEngine"])
    ],
    dependencies: [
        .package(path: "../FrameRecCore")
    ],
    targets: [
        .target(
            name: "FrameRecEngine",
            dependencies: ["FrameRecCore"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(
            name: "FrameRecEngineTests",
            dependencies: ["FrameRecEngine", "FrameRecCore"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        )
    ]
)
