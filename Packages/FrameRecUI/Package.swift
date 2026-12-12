// swift-tools-version: 6.0
import PackageDescription

// The UI layer is macOS-only by nature, so depending on FrameRecSystem is fine.
// It still contains no capture or encoding logic: every button calls a closure
// the app supplies.
let package = Package(
    name: "FrameRecUI",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "FrameRecDesignSystem", targets: ["FrameRecDesignSystem"]),
        .library(name: "FrameRecFeatures", targets: ["FrameRecFeatures"])
    ],
    dependencies: [
        .package(path: "../FrameRecCore"),
        .package(path: "../FrameRecEngine"),
        .package(path: "../FrameRecPlatformMac")
    ],
    targets: [
        .target(
            name: "FrameRecDesignSystem",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .target(
            name: "FrameRecFeatures",
            dependencies: [
                "FrameRecDesignSystem",
                .product(name: "FrameRecCore", package: "FrameRecCore"),
                .product(name: "FrameRecEngine", package: "FrameRecEngine"),
                .product(name: "FrameRecSystem", package: "FrameRecPlatformMac")
            ],
            swiftSettings: [.swiftLanguageMode(.v5)]
        )
    ]
)
