// swift-tools-version: 6.0
import PackageDescription

// FrameRecCore is deliberately platform-free: no AppKit, AVFoundation,
// ScreenCaptureKit or CoreVideo imports are allowed here. Everything the
// recording engine needs from the operating system is expressed as a protocol
// so that the whole pipeline can be exercised with fakes in unit tests and
// re-implemented on other platforms without touching this module.
//
// The rule is enforced in CI by Scripts/check-core-purity.sh.
let package = Package(
    name: "FrameRecCore",
    products: [
        .library(name: "FrameRecCore", targets: ["FrameRecCore"])
    ],
    targets: [
        .target(
            name: "FrameRecCore",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(
            name: "FrameRecCoreTests",
            dependencies: ["FrameRecCore"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        )
    ]
)
