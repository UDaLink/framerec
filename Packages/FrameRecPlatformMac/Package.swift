// swift-tools-version: 6.0
import PackageDescription

// Every macOS-specific implementation lives here, split by capability so a
// future FrameRecPlatformWin can mirror the layout module for module.
let package = Package(
    name: "FrameRecPlatformMac",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "FrameRecCapture", targets: ["FrameRecCapture"]),
        .library(name: "FrameRecAudio", targets: ["FrameRecAudio"]),
        .library(name: "FrameRecEncoder", targets: ["FrameRecEncoder"]),
        .library(name: "FrameRecRender", targets: ["FrameRecRender"]),
        .library(name: "FrameRecCamera", targets: ["FrameRecCamera"]),
        .library(name: "FrameRecSystem", targets: ["FrameRecSystem"])
    ],
    dependencies: [
        .package(path: "../FrameRecCore")
    ],
    targets: [
        .target(
            name: "FrameRecCapture",
            dependencies: [
                .product(name: "FrameRecCore", package: "FrameRecCore"),
                "FrameRecRender"
            ],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .target(
            name: "FrameRecAudio",
            dependencies: [.product(name: "FrameRecCore", package: "FrameRecCore")],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .target(
            name: "FrameRecEncoder",
            dependencies: [.product(name: "FrameRecCore", package: "FrameRecCore")],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .target(
            name: "FrameRecRender",
            dependencies: [
                .product(name: "FrameRecCore", package: "FrameRecCore"),
                "FrameRecEncoder"
            ],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .target(
            name: "FrameRecCamera",
            dependencies: [.product(name: "FrameRecCore", package: "FrameRecCore")],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .target(
            name: "FrameRecSystem",
            dependencies: [.product(name: "FrameRecCore", package: "FrameRecCore")],
            swiftSettings: [.swiftLanguageMode(.v5)]
        )
    ]
)
