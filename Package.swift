// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Valdis",
    defaultLocalization: "en",
    platforms: [
        .macOS(.v15),
        .iOS(.v18)
    ],
    products: [
        // Пока только библиотека, чтобы тесты и линтеры могли линковаться
        .library(name: "Valdis", targets: ["Valdis"])
    ],
    dependencies: [
        .package(url: "https://github.com/pointfreeco/swift-composable-architecture.git", from: "1.25.5"),
        .package(url: "https://github.com/gonzalezreal/MarkdownUI", from: "2.4.1"),
        .package(url: "https://github.com/vapor/vapor.git", from: "4.121.0"),
        .package(url: "https://github.com/shura-v/WhisperKit.git", branch: "reuse-compatible-audio-session"),
        .package(url: "https://github.com/lawallet/TikTokenSwift", branch: "main"),
        .package(url: "https://github.com/gonzalezreal/textual", from: "0.1.1"),
        .package(url: "https://github.com/MacPaw/OpenAI.git", from: "0.4.7"),
        .package(url: "https://github.com/jamesrochabrun/SwiftAnthropic", from: "1.4.0"),
        .package(url: "https://github.com/modelcontextprotocol/swift-sdk.git", from: "0.12.0")
    ],
    targets: [
        .target(
            name: "Valdis",
            dependencies: [
                .product(name: "ComposableArchitecture", package: "swift-composable-architecture"),
                .product(name: "MarkdownUI", package: "MarkdownUI"),
                .product(name: "Vapor", package: "vapor"),
                .product(name: "TTSKit", package: "whisperkit"),
                .product(name: "WhisperKit", package: "whisperkit"),
                .product(name: "TikTokenSwift", package: "tiktokenswift"),
                .product(name: "Textual", package: "textual"),
                .product(name: "OpenAI", package: "openai"),
                .product(name: "SwiftAnthropic", package: "SwiftAnthropic")
            ],
            path: "Valdis",
            exclude: [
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
