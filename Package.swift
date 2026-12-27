// swift-tools-version: 6.4

import PackageDescription

/// Async functions run on the actor of the caller, as in the fp-swift packages.
let settings: [SwiftSetting] = [
    .enableUpcomingFeature("NonisolatedNonsendingByDefault")
]

let package = Package(
    name: "BytesReader",
    platforms: [
        .macOS(.v27), .iOS(.v27), .tvOS(.v27), .watchOS(.v27), .visionOS(.v27),
    ],
    products: [
        .library(name: "BytesReader", targets: ["BytesReader"])
    ],
    dependencies: [
        .package(url: "https://github.com/velocityzen/fp-swift", from: "4.9.0"),
        .package(url: "https://github.com/velocityzen/fp-swift-bracket", from: "3.0.3"),
        // Property-based tests. Only a test target uses this package.
        .package(url: "https://github.com/velocityzen/hegel-swift", from: "0.53.0"),
    ],
    targets: [
        .target(
            name: "BytesReader",
            dependencies: [
                .product(name: "FP", package: "fp-swift"),
                .product(name: "FPBracket", package: "fp-swift-bracket"),
            ],
            swiftSettings: settings
        ),
        .testTarget(
            name: "BytesReaderTests",
            dependencies: ["BytesReader", "TemporaryFiles"],
            swiftSettings: settings
        ),
        // A folder for the files of a test. No product contains this target.
        .target(
            name: "TemporaryFiles",
            path: "Tests/TemporaryFiles",
            swiftSettings: settings
        ),
        // The engine of Hegel is available only on macOS and Linux. On the other platforms this
        // target is empty, because each file is behind `#if os(macOS) || os(Linux)`.
        .testTarget(
            name: "BytesReaderPropertyTests",
            dependencies: [
                "BytesReader",
                "TemporaryFiles",
                .product(
                    name: "HegelTesting", package: "hegel-swift",
                    condition: .when(platforms: [.macOS, .linux])),
            ],
            swiftSettings: settings
        ),
    ],
    swiftLanguageModes: [.v6]
)
