// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Benchmarks",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "FrameRecBench", targets: ["FrameRecBench"])
    ],
    dependencies: [
        .package(path: "../Packages/FrameRecCore"),
        .package(path: "../Packages/FrameRecEngine")
    ],
    targets: [
        .executableTarget(
            name: "FrameRecBench",
            dependencies: [
                .product(name: "FrameRecCore", package: "FrameRecCore"),
                .product(name: "FrameRecEngine", package: "FrameRecEngine")
            ],
            swiftSettings: [.swiftLanguageMode(.v5)]
        )
    ]
)
