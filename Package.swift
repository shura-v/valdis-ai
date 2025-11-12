// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Valdis",
    defaultLocalization: "en",
    platforms: [
        .macOS(.v15),
        .iOS(.v17)
    ],
    products: [
        // Пока только библиотека, чтобы тесты и линтеры могли линковаться
        .library(name: "Valdis", targets: ["Valdis"])
    ],
    dependencies: [
        .package(url: "https://github.com/pointfreeco/swift-composable-architecture.git", from: "1.23.0"),
        .package(url: "https://github.com/gonzalezreal/MarkdownUI", from: "2.4.1"),
        .package(url: "https://github.com/vapor/vapor.git", from: "4.117.0"),
        .package(url: "https://github.com/argmaxinc/WhisperKit.git", branch: "main"),
        .package(url: "https://github.com/apple/swift-async-algorithms.git", from: "1.0.4"),
    ],
    targets: [
        .target(
            name: "Valdis",
            dependencies: [
                .product(name: "ComposableArchitecture", package: "swift-composable-architecture"),
                .product(name: "MarkdownUI", package: "MarkdownUI"),
                .product(name: "Vapor", package: "vapor"),
                .product(name: "WhisperKit", package: "whisperkit"),
                .product(name: "AsyncAlgorithms", package: "swift-async-algorithms"),
            ],
            path: "Valdis",
            exclude: [
                "Valdis.entitlements",
                "Assets.xcassets",
                "Info.plist"
            ],
            swiftSettings: [
                .define("SWIFTPM")
            ],
            linkerSettings: [
                .linkedFramework("SwiftData", .when(platforms: [.macOS, .iOS]))
            ]
        ),
        .testTarget(
            name: "ValdisTests",
            dependencies: ["Valdis"],
            path: "ValdisTests",
            exclude: [
                "ValdisTests.xctestplan"
            ],
            swiftSettings: [
                .define("SWIFTPM")
            ],
            linkerSettings: [
                .linkedFramework("SwiftData", .when(platforms: [.macOS, .iOS]))
            ]
        )
    ],
    swiftLanguageModes: [.v6]
)
