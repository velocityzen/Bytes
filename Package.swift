// swift-tools-version: 6.4

import PackageDescription

/// Async functions run on the actor of the caller, as in the fp-swift packages.
let settings: [SwiftSetting] = [
    .enableUpcomingFeature("NonisolatedNonsendingByDefault")
]

/// In the library, the compiler warns about each use of unsafe code that has no `unsafe` mark.
let librarySettings = settings + [.strictMemorySafety()]

let package = Package(
    name: "Bytes",
    platforms: [
        .macOS(.v27), .iOS(.v27), .tvOS(.v27), .watchOS(.v27), .visionOS(.v27),
    ],
    products: [
        .library(name: "Bytes", targets: ["Bytes"])
    ],
    dependencies: [
        .package(url: "https://github.com/velocityzen/fp-swift", from: "4.9.0"),
        .package(url: "https://github.com/velocityzen/fp-swift-bracket", from: "3.0.3"),
        // Property-based tests. Only a test target uses this package.
        .package(url: "https://github.com/velocityzen/hegel-swift", from: "0.53.0"),
    ],
    targets: [
        .target(
            name: "Bytes",
            dependencies: [
                .product(name: "FP", package: "fp-swift"),
                .product(name: "FPBracket", package: "fp-swift-bracket"),
            ],
            swiftSettings: librarySettings
        ),
        .testTarget(
            name: "BytesTests",
            dependencies: ["Bytes", "TemporaryFiles"],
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
            name: "BytesPropertyTests",
            dependencies: [
                "Bytes",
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
