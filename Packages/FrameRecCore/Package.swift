// swift-tools-version: 6.0
import PackageDescription

// FrameRecCore is deliberately platform-free: no AppKit, AVFoundation,
// ScreenCaptureKit or CoreVideo imports are allowed here. Everything the
// recording engine needs from the operating system is expressed as a protocol
// so that the whole pipeline can be exercised with fakes in unit tests and
// re-implemented on other platforms without touching this module.
//
// The rule is enforced in CI by Scripts/check-core-purity.sh.
//
// The macOS 14 floor is the app's minimum, not a Core requirement: the module
// itself only uses Foundation. It is declared so `swift test` on an older
// toolchain does not fall back to a macOS 10.x deployment target and reject
// modern Foundation APIs.
let package = Package(
    name: "FrameRecCore",
    platforms: [.macOS(.v14)],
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
